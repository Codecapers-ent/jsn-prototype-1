# How jsn works

This doc is for someone about to change the compiler. It covers how the parts fit together and why they are built the way they are. The language itself is defined in [language.md](language.md).

## The pipeline

`main.zig` is the entry point. It reads the command-line arguments, calls the compiler library in `src/lib/` and writes the executable file. The library reads source files only through a file opener that `main.zig` passes in. `main.zig` passes one that opens files on disk, and the unit tests pass one that serves files from a table in memory, so the unit tests can call every part of the library without touching the disk.

The compiler loads every module, then runs two more stages in order, as Zig's own compiler does:

```mermaid
flowchart LR
    main["main.zig<br>reads the arguments"] -- "entry path" --> queue["Queue of files<br>seeded with the entry file<br>kept by the calling thread"]
    queue -- "job: one file" --> workers["Up to --parallel workers<br>each streams one file<br>through the tokenizer and parser"]
    workers -- "report: syntax tree<br>and import paths" --> queue
    queue -- "one syntax tree<br>per module" --> resolver["Resolver"]
    resolver -- "resolved program" --> code_generator["Code generator"]
    code_generator -- "executable bytes" --> main_write["main.zig<br>writes the file"]
    main_write --> executable_file[/"main"/]
    queue -. "first error<br>in load order" .-> report["main.zig<br>prints file:line:column"]
    resolver -. "error" .-> report
    code_generator -. "error" .-> report
```

1. **Loading.** The thread that called `compile` keeps a queue of files to load, seeded with the entry file, and a set of every file the queue has ever held. It sends the files at the front of the queue to the workers, one job per worker at a time, so as many files load at once as `--parallel` allows, 10 unless the command line says otherwise. A worker opens its file and streams it through the tokenizer and the parser. Each time the parser reads the module specifier of an import or export, the worker resolves the module path against the directory of the importing module and normalizes it. When the file is done, the worker sends back a report with the syntax tree and the paths of the files it imports, and the calling thread adds each of those files to the queue unless the set already has it. So each file is loaded once, however many modules import it, and a cycle of imports ends. Loading is over when the queue is empty and no job is still with a worker, because only a report can add to the queue.
   - **Tokenizer.** It reads one module's source from a stream, through the worker's 64 KiB read buffer, taking whitespace and the bytes of each identifier, string literal, comment or number a whole buffered run at a time and the other tokens a byte at a time, and gives the parser one token at a time. It skips whitespace and comments, counts lines and columns as it goes, so each token carries the line and column where it starts, and notes whether a line terminator came before the token, which automatic semicolon insertion needs. The text of an identifier, the value of a string literal and the source of a number, a template or a regular expression are copied into the tokenizer's two text buffers, because the bytes they were read from are overwritten by the next read. A `/` can start a regular expression or be division, and a `}` can end a block or continue a template, and only the parser knows which. So the tokenizer gives `/`, `/=` and `}` as punctuators, and the parser asks it to read on from there as a regular expression or the rest of a template when the grammar expects one.
   - **Parser.** It is a recursive descent parser for the whole grammar of an ECMAScript 2025 module in [language.md](language.md), with one function for each grammar rule. It holds the current token and at most the one after it, and reads them from the tokenizer one at a time. It parses one top-level item of the module at a time into a syntax tree in `syntax-tree.zig`, with the node types of ESTree, and hands the item on. Binary operators are parsed by precedence climbing over the precedence table, and a parenthesized list, an array literal or an object literal is parsed as an expression and turned into a pattern when a `=` or `=>` after it shows it was one. The parser keeps flags for the function it is in, such as whether it is async or a generator, and the labels around the current statement, so it can check where `await`, `yield`, `return`, `break`, `continue`, `super` and `new.target` stand. It passes each module specifier of a static import or export to the compiler while the specifier is the current token, before it reads further, so the compiler starts loading that file while the parser carries on, and a syntax error later in the file never hides an import before it.
   - **Module builder.** It takes each top-level item from the parser, checks it against the compiled grammar in [language.md](language.md), and adds it to the tree in `ast.zig` that the resolver and the code generator read: an import, a function or the entry call. It reports an error at an item outside the compiled grammar. It treats the entry module as an `entry_module` and the others as an `imported_module`, and collects the imports into one list per module wherever they stand in the file, so the later stages never depend on where an import was. Once an item is in the module's tree, the item's syntax tree is cleared for the next item.
   - **Load order.** Workers finish their files in whatever order the disk and the scheduler give, so the order modules finish loading changes from run to run. When loading is over, the compiler puts the modules in load order: the entry module first, then breadth first through the imports, in the order each module declares them. Everything after loading, and the choice of which error to report, works in load order, so the compiler gives the same executable and the same error for the same files, whatever `--parallel` is and whatever order the files finished in.
2. **Resolver.** It builds each module's set of names from its function declarations and imports, and reports a name that appears twice. It checks that each imported name is an exported function of the imported module, and points each call, the entry call included, at the function it names in whichever module declares it.
3. **Code generator.** It walks the resolved program and writes the whole executable file for one target into one buffer: the headers of its file format, the machine code, the strings and, for macOS and Windows, the import data and the code signature.

### Printing the syntax tree

`jsn --parse <source.js>` runs only the tokenizer and the parser, on the calling thread, over the one file it names. `syntax-tree-printer.zig` prints each top-level item's syntax tree to standard output as soon as the parser hands it on, then the tree is cleared for the next item, so a file of any size prints with the memory of its largest item. It is how the smoke tests check the parser's trees against acorn's, and how a person can see how jsn reads a piece of JavaScript.

### Workers

The calling thread and the workers share no data structures and take no locks of their own. They talk only through two queues of messages, `std.Io.Queue` from the standard library: one of jobs, from the calling thread to the workers, and one of reports, from the workers back. A job names one file, and a report hands back what the worker made of it. Only the calling thread reads or changes the queue of files and the set of files, so the order of the queue, and with it every result, is decided in one place. Each message queue holds one message for each worker, and the calling thread never has more jobs out than there are workers, so sending a job never waits and no thread can wait on another in a circle.

`compile` starts the workers through `std.Io`, as tasks of one group. When the system cannot start as many tasks at once as `--parallel` asks for, the compiler runs with as many as it could start. When it can start none, the calling thread loads each file itself, through the same queues, and the result is the same. The workers stay until the executable is built, because each frees its own syntax trees, and then the calling thread closes the queue of jobs, which tells each worker to free what it made and stop, and waits for them all.

A worker opens its file only while it reads it, and reads it through a buffer of its own, so at most `--parallel` files are open and at most `--parallel` buffers are in use at any time.

## Memory

```mermaid
flowchart TB
    buffer["Read buffer per worker<br>64 KiB, reused for each file the worker loads"]
    token["Current and next token per worker<br>overwritten as the parser moves on"]
    item["Syntax tree of one top-level item per worker<br>cleared after each item"]
    tree["Module tree per module<br>in its worker's allocator, read by the calling thread,<br>freed by that worker after code generation"]
    executable["Executable buffer<br>owned by main.zig after code generation"]
    buffer -- "the tokenizer reads bytes from" --> token
    token -- "the parser copies names, values and sources into" --> item
    item -- "the module builder copies names, paths and messages into" --> tree
    tree -- "the code generator builds" --> executable
```

- The compiler never holds a whole source file in memory, the entry file included. Each worker reads through its own fixed-size buffer, and the bytes in it are gone once the tokenizer has read past them.
- The tokenizer and parser keep only the current token and the next one. There is no list of tokens.
- The parser builds the syntax tree of one top-level item at a time, in three lists that the tree owns: the nodes, the lists of child nodes and the bytes of the names and values. The module builder copies what the compiled grammar needs out of it, and the lists are cleared but keep their memory for the next item. So the memory a syntax tree takes grows with the largest top-level item in the file, not with the size of the file. While the parser builds a list of child nodes whose length it does not know yet, such as the statements of a block, it keeps them on a stack that it reuses for every list.
- Each module's tree in `ast.zig` owns copies of the names, module paths and messages it holds, with the line and column of each, and its lists of imports, functions and statements. The worker that loaded the module frees it once the code generator is done. So the memory a compile needs grows with the names and messages in the program, not with the size of its files: whitespace takes no memory at all.
- Each thread has an allocator of its own, and each allocation is freed with the allocator that made it, on the thread that made it. The calling thread uses the allocator `compile` is given, for the queue, the set of files and everything after loading. Each worker makes its own worker allocator in `worker-allocator.zig` when it starts, and allocates its syntax trees, its tokenizer's text and its import paths with it. The calling thread only reads a worker's trees, after the report that hands them over, and the worker frees them when compiling is over.
- A worker allocator never waits on a lock, because only its own thread uses it. It cuts slabs of 4 MiB into blocks of one size each, a power of two, keeps freed blocks for the next allocation of the same size and gives every slab back to the system when its worker stops. Blocks larger than half a slab come straight from the system. A slab must start on a multiple of its own size, so a block's slab can be found from the block's address. The allocator asks the system for twice a slab's size, aligned only to a page, and uses the aligned slab inside it, because Windows cannot map memory aligned to more than its 64 KiB allocation granularity, and Zig's page allocator fails on Windows when asked for it. This matters for speed in two ways. With one allocator shared by every worker, workers waited on each other to allocate, and ten workers on two CPUs compiled a large program more slowly than one worker did. And an allocator that gives memory back to the system after each file makes the system stop every CPU the process runs on to forget the old pages, which costs most on the virtual machines CI runs on. Slabs this size hold all but the largest lists of a syntax tree, so a worker reuses the same memory for file after file.
- The queue, the set of files and the list of modules belong to the calling thread and are freed at the end of the compile.
- The resolver's tables, the set of names per module and the function each call names, belong to the compiler and are freed once the code generator is done.
- The code generator works out the file size before it writes anything, makes one allocation of exactly that size and returns it. `main.zig` frees it after writing the file.
- When the program has an error, the path in the error report is a copy that belongs to `main.zig`, which frees it after printing the error.

## Errors

The tokenizer, the parser, the module builder and the resolver report every error in the program the same way. Each fills in a `Diagnostic` with the line and column of the problem and a message, then returns `error.InvalidSyntax` for a syntax error or an item outside the compiled grammar, or `error.InvalidProgram` for an error the resolver finds. The compiler pairs the `Diagnostic` with the module it is in. `compile` then fills in an `ErrorReport` with a copy of that module's path, the line and column and the message, because the modules are freed before it returns. `main.zig` prints `<file>:<line>:<column>: <message>` and frees the path.

An error in one file does not stop the other files loading, because an error in a file earlier in load order may still be on its way. When loading is over, the compiler reports the error of the module that comes first in load order, and within that module the error that comes first in the file. A module whose parse fails has no imports after the error, so the load order up to that module is the same in every run. The first error stops the compile, so the resolver runs only when every module loaded.

When the file opener cannot open or read an imported file, the compiler reports it the same way, at the module path of the first import of that file in load order, and returns `error.InvalidProgram`. When the entry file itself cannot be opened or read, no import points at it, so `compile` returns `error.EntryFileNotFound` or `error.EntryFileUnreadable` and `main.zig` reports it with the entry path. Running out of memory is the only other error the library returns. `main.zig` also reports an executable it cannot write.

A file can be any size, because it is never held whole and lines and columns are 64-bit numbers. The executable has a limit for each processor, which [Size limits](#size-limits) explains, and the code generator reports an error at the statement that would take it past.

## The executable

The code generator writes the executable for one target, which `main.zig` passes to `compile`: the platform jsn runs on, or the one `--target` names. The targets are the platforms in the README's table. It encodes the machine code and writes the whole file itself, headers and all, the way Zig's own backends and linkers do:

| Target | File format | Machine code | How the program writes and exits |
| --- | --- | --- | --- |
| `x86_64-linux` | Static ELF, as Zig's `src/link/Elf2.zig` writes it. | x86_64, from the table in Zig's `src/codegen/x86_64/encodings.zon`. | The `write` and `exit_group` system calls, as Zig's start code makes them on Linux. |
| `aarch64-linux` | Static ELF, as Zig's `src/link/Elf2.zig` writes it. | aarch64, from the encodings in Zig's `src/codegen/aarch64/encoding.zig`. | The `write` and `exit_group` system calls, with `svc #0`. |
| `x86_64-macos` | Mach-O, as Zig's `src/link/MachO.zig` writes it, with an ad-hoc code signature as `src/link/MachO/CodeSignature.zig` writes it. | x86_64. | Calls `write` and `exit` in libSystem, which dyld binds when it loads the program, because macOS has no stable system call interface and Zig links libSystem on macOS too. |
| `aarch64-macos` | Mach-O with an ad-hoc code signature, which macOS on Apple silicon refuses to run without. | aarch64. | Calls `write` and `exit` in libSystem. |
| `x86_64-windows` | PE32+ console program, as Zig's `src/link/Coff.zig` writes it. | x86_64. | Calls `GetStdHandle`, `WriteFile` and `ExitProcess` in kernel32.dll, which the Windows loader binds through the import table. These are the documented Windows API. |
| `aarch64-windows` | PE32+ console program for Arm64. | aarch64. | Calls `GetStdHandle`, `WriteFile` and `ExitProcess` in kernel32.dll. |

Every target follows its platform's calling convention for the library calls, as Zig's `abi.zig` files for each processor describe: System V on x86_64 Linux and macOS, the Microsoft x64 convention on x86_64 Windows, and the Arm64 procedure call standard on aarch64, with Apple's and Microsoft's variants of it.

### Layout

Every target lays out its code in the same order, after the headers of its file format:

| Part | What it is |
| --- | --- |
| Headers | The headers of the file format: an ELF file header and program header, the Mach-O header and load commands, or the DOS, PE and section headers. |
| Failure code | Ends the process with exit code 1. |
| Entry code | The entry address is the start of this code. On Windows it first gets the handle of standard output with `GetStdHandle` and keeps it in a register the Windows calling convention preserves: `r12` on x86_64 and `x19` on aarch64. Then it calls the function the entry call names. |
| Success code | Ends the process with exit code 0. The entry code runs into it when the call returns. |
| Function code | One block per function in every module, in load order and then declaration order. Each block has one piece of code per statement, in order, then a return. A `console.log` statement is a write block: it writes its string and line feed to standard output, then jumps to the failure code unless the write succeeded and wrote every byte. A function call statement is a call to the start of the named function's block. |
| Strings | Each message followed by a line feed, in the order of the `console.log` statements in the function code. |
| Imports | Mach-O and PE only: the table the loader fills with the address of each library function, and the data that names the functions it binds. |
| Code signature | Mach-O only, last in the file. |

When the executable runs, control moves through the code like this. `examples/functions.js` starts at its entry code, calls `main`, and `main` calls `greet` and `finish`, each of which returns to the statement after its call.

```mermaid
flowchart TB
    entry(["The operating system starts the process at the entry address"]) --> entry_code["Entry code<br>call main"]
    entry_code --> function_block["Function block<br>write blocks and calls, in order"]
    function_block -- "call" --> other_function["Another function block"]
    other_function -- "return" --> function_block
    function_block -- "return" --> success["Success code<br>exit with code 0"]
    function_block -- "a write fails" --> failure["Failure code, first in the code<br>exit with code 1"]
    other_function -- "a write fails" --> failure
```

### File formats

- **ELF.** One readable and executable segment maps the whole file at `0x400000`, where Linux linkers put an executable that is not position independent. Its alignment is 64 KiB, the largest page size aarch64 Linux uses, so the same file loads whatever page size the kernel has. The program makes system calls itself and needs no library.
- **Mach-O.** The file has the segments every macOS executable has: `__PAGEZERO`, which reserves the low 4 GiB so a null pointer faults, `__TEXT` at `0x100000000` with the headers, the code and the strings, `__DATA` with the `__got` section, which holds the addresses of `write` and `exit`, and `__LINKEDIT` with the bind opcodes, the symbol table, the indirect symbol table, the string table and the code signature. The load commands name dyld as the dynamic linker, libSystem as the one library, the entry code as `LC_MAIN`, the macOS version it needs (11.0) and a UUID made from two XxHash3 hashes of the code, which reads the code many times faster than SHA-256 and is the same on every compile of the same program. Segments are aligned to the page size of the processor: 16 KiB on aarch64 and 4 KiB on x86_64. The executable is position independent (`MH_PIE`), as macOS requires on Apple silicon, so the code reaches every string and every `__got` entry relative to its own address.
- **Code signature.** macOS on Apple silicon runs only signed code, so the Mach-O file ends with an ad-hoc signature like the one Zig's linker and Apple's `ld` write: a code directory with the SHA-256 hash of every 4 KiB page of the file before the signature, flagged as ad-hoc and signed by the linker, under the identifier `jsn-executable`. It needs no certificate. The x86_64 file has the same signature, as Zig's linker gives it. Hashing every page is most of the time a compile for macOS takes on a processor with no SHA-256 instructions, such as the Intel processors of the macOS x86_64 runners, so the pages are split into runs of at least 256 and hashed on up to 8 threads at once.
- **PE.** The file starts with a DOS header that points at the PE header, then the COFF file header, the PE32+ optional header and two section headers. The `.text` section holds the code and the strings, readable and executable, and the `.idata` section holds the import directory, the import lookup table, the import address table that the loader fills in, and the names of kernel32.dll and its three functions. The program is a console program with the image base `0x140000000`, high-entropy address space layout randomization and data execution prevention turned on, as Zig's linker sets them. Its code is position independent, so it needs no base relocations wherever the loader puts it. It reserves 1 MiB of stack, the size Microsoft's linker reserves by default.

### Machine code

- **x86_64.** A call is `call` with a 32-bit displacement, which pushes the return address, and a function returns with `ret`. The Linux code loads each string's address as a 64-bit constant, because the file always loads at `0x400000`. The macOS and Windows code loads it relative to the instruction pointer, because those files are position independent, and calls a library function through its entry in `__got` or the import address table. Both calling conventions want the stack 16-byte aligned at a library call, and each call between the program's own functions moves it by 8 bytes, so a write block keeps the stack pointer in `rbx`, aligns the stack, makes the call and puts the stack pointer back. Windows also needs 32 bytes of shadow space and the fifth argument of `WriteFile` on the stack, and `WriteFile` returns the number of bytes it wrote in a stack slot, which the write block compares with the length of the string.
- **aarch64.** A call is `bl`, which puts the return address in the link register `x30`, so every function block starts by pushing `x29` and `x30` on the stack with `stp` and ends by popping them with `ldp` before `ret`. That keeps the stack 16-byte aligned, as the Arm64 procedure call standard requires. The code loads each string's address with `adrp` and `add`, relative to its own address, and the address of a library function with `adrp` and `ldr` from its `__got` or import address table entry, then calls it with `blr`. A conditional branch reaches only 1 MiB, so a write block checks its result with a conditional branch over an unconditional `b` to the failure code, which reaches 128 MiB.

### Size limits

Every call and every jump to the failure code has a limited reach, so the executable has a limit: just under 2 GiB on x86_64, where calls and jumps are 32-bit, and just under 128 MiB on aarch64, where `bl` and `b` reach 128 MiB. The code generator works out the size of the file before writing it, and when a statement would take it past the limit of its target, it reports an error at that statement and returns `error.InvalidProgram`. A function ends with a return that no statement stands for, so when that return would take it past, the error points at the function's name.

### Design choices

The design choices that keep the code generator simple:

- **Fixed-size code blocks.** For each target, every write block, call, function start, return and exit block has a known size. The code generator works out where each function's block, the strings and the imports start before writing any code, so it writes each string address, each import address and each call's offset in one pass. The Mach-O code signature is the one part written after the rest, because it hashes the bytes before it, but its size is known in advance from the size of the file.
- **Code and strings together.** The code and the strings are only read and executed, never written, so they share one segment or section. Only the Mach-O `__got` and the PE import address table are written, by the loader, so they have a writable section of their own.
- **Every function written once.** Each function gets one block, whether the program calls it or not, and every call to it uses that block. Two modules that import the same function call the same block.
- **Failure code first.** Each write block's jump to the failure code goes backwards to an address that is already known, so no jump is filled in later.
- **One check per write.** A failed Linux `write` system call returns a negative error number, a failed libSystem `write` returns -1, and a short write returns a smaller count, so one comparison with the expected count catches all three. `WriteFile` returns zero when it fails and the count in its stack slot, so the Windows write block checks both.
- **The process stack for calls.** Each call that has not returned holds its return address on the stack the operating system gives the process: 8 bytes on x86_64 and 16 on aarch64, where `x29` goes with it. A function that calls itself, directly or through others, never returns, because the language has no conditions yet, so the stack grows until it reaches its limit. Linux and macOS then end the process with `SIGSEGV`. Windows ends it with the exception code `STATUS_STACK_OVERFLOW`. The executable does not check the stack itself. A failed write jumps straight to the failure code from any depth, because the exit call ends the process whatever is on the stack.
- **The platform's own exit.** The Linux code ends with `exit_group`, as Zig's start code does. The macOS code calls libSystem's `exit` and the Windows code calls `ExitProcess`, and neither returns.

## Testing

- **Unit tests.** Each library file has its tests beside it in a file of the same name ending in `.test.zig`. The encoder and code generator tests compare bytes with the encoding an assembler gives for each instruction, for both processors. The code generator tests build every program for every target. The ELF, Mach-O and PE tests read the headers back with the readers and types in `std.elf`, `std.macho` and `std.coff`, and the code signature test hashes the pages again and compares. Every function that allocates has a test that fails each of its allocations in turn and checks no memory leaks.
- **Smoke tests.** Each example has a smoke test that compiles it, runs the result and checks its output and exit codes, including the failure exit when a write to standard output fails. On Linux standard output is `/dev/full`, where every write fails. macOS has no `/dev/full`, and Git Bash's `/dev/full` exists only for programs built for Git Bash itself, so on macOS and Windows standard output is a file opened only for reading, where every write fails too. `scripts/smoke-test-lib.sh` picks the way for the platform it runs on, and knows how each platform reports a process its stack overflow ended. `scripts/test-hello-world.sh` covers `examples/hello.js`. Every other example has its own `scripts/test-<example>.sh`, which checks that its `console.log` lines come out in the expected order, using the shared steps in `scripts/smoke-test-lib.sh`, so a new example needs only a short script. The recursion test runs its executable with a small stack size limit, checks the lines it printed and checks that the kernel ended it with `SIGSEGV`.
- **Syntax examples.** Each file in `examples/syntax/` is a module that uses one area of the grammar, such as classes, destructuring or operator precedence, with its syntax tree in a `.tree` file beside it. `scripts/test-syntax.sh` runs `jsn --parse` on each one and checks that it prints exactly that tree. The trees were checked against the trees acorn builds for the same files, because acorn is a JavaScript parser that follows ESTree. Each file in `examples/syntax-errors/` breaks one rule of the grammar, with the error the compiler prints for it in a `.error` file beside it, and `scripts/test-syntax-errors.sh` checks each one. `scripts/test-compiled-syntax.sh` compiles and runs an example that uses the parts of the grammar the compiled grammar shares with the parser's, such as comments, semicolons and escapes, and checks that an item outside the compiled grammar is reported.
- **Module loading.** The unit tests compile programs from a table of files in memory, through the same file opener interface `main.zig` uses, so imports, missing files, cycles of imports and every resolver error are tested without touching the disk. The in-memory files hand out their bytes a few at a time, so every token is tested across the edge of a read.
- **Worker allocator.** Its unit tests check that it hands out blocks from slabs, reuses a freed block, takes a new slab when one is used up, sends large blocks to the backing allocator, reports a leak and frees everything when the backing allocator runs out. The tests back it with the test allocator, so a slab it fails to give back is a leak the test reports.
- **Messages between threads.** Unit tests drive the calling thread's side and the worker's side of the job and report queues separately: a worker that loads jobs until its queue closes, a calling thread that loads every file itself when no worker could start, and a report that ran out of memory.
- **Parallel loading.** A unit test compiles a program whose entry module imports two files, with an in-memory opener that will not finish reading the first file until the second has been opened, so the test passes only when two workers load at once. Other unit tests compile the same program with `--parallel` 1 and with more, and with the files finishing in different orders, and check that the executables and the reported errors are the same.
- **Streaming.** `scripts/test-large-file.sh` compiles a generated entry module and imported module far larger than the memory the compiler is allowed to use, and checks the executable's output and the compiler's peak memory. `scripts/test-many-modules.sh` compiles `examples/many-modules/main.js`, whose entry module imports many modules that share one more, with different `--parallel` counts and checks that every compile writes the same bytes.
- **Every target.** `scripts/test-targets.sh` compiles `examples/hello.js` for every target from one machine and checks the file format and processor in each executable's headers. It runs only by hand, before a push, because the workflows never write an executable for another platform: each workflow job builds jsn on its own platform's runner and runs the unit, smoke and performance tests there.
- **Every function directly.** Every function but `main`, the private helpers included, has tests of its own that call it directly, as well as running under the tests of the functions that call it.
- **Coverage.** `scripts/test-coverage.sh` runs the unit tests and one compile and one measure under kcov and fails unless every line of `src/` ran. The compile covers `main`, which a unit test cannot call because it ends the process. `build.zig` builds both binaries with the LLVM backend, because kcov reads the line tables LLVM writes.
- **Performance.** Each `scripts/perf-*.sh` test compiles a generated program, or an example, with the optimized compiler and fails when the compile time or peak memory is above its target. [performance.md](performance.md) lists the targets. `scripts/test-performance.sh` runs them one at a time.
- **CI.** The [Test Compiler workflow](workflows/test-compiler.md) runs the unit tests, the smoke tests and the performance tests on every platform, each suite on each platform in its own job, and the coverage check on Linux x86_64, on every push to `main` and on pull requests. The scripts it calls write an overview of each suite to the run page, the same overview they print in a local run.
