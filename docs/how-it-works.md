# How jsn works

This doc is for someone about to change the compiler. It covers how the parts fit together and why they are built the way they are. The language itself is defined in [language.md](language.md).

## The pipeline

`main.zig` is the entry point. It reads the command-line arguments, calls the compiler library in `src/lib/` and writes the executable file. The library reads source files only through a file opener that `main.zig` passes in. `main.zig` passes one that opens files on disk, and the unit tests pass one that serves files from a table in memory, so the unit tests can call every part of the library without touching the disk.

The compiler loads every module, then runs two more stages in order, as Zig's own compiler does:

```mermaid
flowchart LR
    main["main.zig<br>reads the arguments"] -- "entry path" --> queue["Queue of files<br>seeded with the entry file"]
    queue -- "next file" --> workers["Up to --parallel workers<br>each streams one file<br>through the tokenizer and parser"]
    workers -- "each new import" --> queue
    workers -- "one syntax tree<br>per module" --> resolver["Resolver"]
    resolver -- "resolved program" --> code_generator["Code generator"]
    code_generator -- "executable bytes" --> main_write["main.zig<br>writes the file"]
    main_write --> executable_file[/"main"/]
    workers -. "error" .-> report["main.zig<br>prints file:line:column"]
    resolver -. "error" .-> report
    code_generator -. "error" .-> report
```

1. **Loading.** The compiler keeps a queue of files to load, seeded with the entry file, and a set of every file the queue has ever held. Workers take files from the front of the queue, as many at once as `--parallel` allows, 10 unless the command line says otherwise. A worker opens its file and streams it through the tokenizer and the parser. Each time the parser finishes an import declaration, the worker resolves the module path against the directory of the importing module, normalizes it and adds the file to the queue unless the set already has it, while it carries on parsing the rest of its own file. So each file is loaded once, however many modules import it, and a cycle of imports ends. Loading is over when the queue is empty and no worker is still parsing, because only a worker that is parsing can add to the queue.
   - **Tokenizer.** It reads one module's source from a stream, one byte at a time through a small buffer, and gives the parser one token at a time. It counts lines and columns as it goes, so each token carries the line and column where it starts. The text of an identifier or a string literal is copied into the module's memory, because the bytes it was read from are overwritten by the next read.
   - **Parser.** It is a recursive descent parser with one function for each grammar rule in [language.md](language.md). It holds the current token and the one after it, which is all the lookahead the grammar needs, and builds the abstract syntax tree in `ast.zig` for one module. It parses the entry module as an `entry_module` and the others as an `imported_module`. It collects the imports into one list per module wherever they stand in the file, so the later stages never depend on where an import was. The grammar has no nested rules, so the parse functions call each other but never recurse.
   - **Load order.** Workers finish their files in whatever order the disk and the scheduler give, so the order modules finish loading changes from run to run. When loading is over, the compiler puts the modules in load order: the entry module first, then breadth first through the imports, in the order each module declares them. Everything after loading, and the choice of which error to report, works in load order, so the compiler gives the same executable and the same error for the same files, whatever `--parallel` is and whatever order the files finished in.
2. **Resolver.** It builds each module's set of names from its function declarations and imports, and reports a name that appears twice. It checks that each imported name is an exported function of the imported module, and points each call, the entry call included, at the function it names in whichever module declares it.
3. **Code generator.** It walks the resolved program and writes the whole executable file into one buffer: ELF headers, machine code and strings.

### Workers

The workers share the queue, the set of files and the list of loaded modules, behind one lock. A worker that finds the queue empty while another worker is still parsing waits until that worker adds a file or finishes. `compile` starts the workers through `std.Io`, as tasks of one group that it waits for. When the system cannot start as many tasks at once as `--parallel` asks for, the compiler runs with as many as it could start, at least one, and the result is the same.

A worker opens its file only while it reads it, and reads it through a buffer of its own, so at most `--parallel` files are open and at most `--parallel` buffers are in use at any time.

## Memory

```mermaid
flowchart TB
    buffer["Read buffer per worker<br>a few KiB, reused for each file the worker loads"]
    token["Current and next token per worker<br>overwritten as the parser moves on"]
    tree["Syntax tree per module<br>owns copies of its names, paths and messages, freed after code generation"]
    executable["Executable buffer<br>owned by main.zig after code generation"]
    buffer -- "the tokenizer reads bytes from" --> token
    token -- "the parser copies names, paths and messages into" --> tree
    tree -- "the code generator builds" --> executable
```

- The compiler never holds a whole source file in memory, the entry file included. Each worker reads through its own fixed-size buffer, and the bytes in it are gone once the tokenizer has read past them.
- The tokenizer and parser keep only the current token and the next one. There is no list of tokens.
- Each module's tree owns copies of the names, module paths and messages it holds, with the line and column of each, and its lists of imports, functions and statements. It is freed once the code generator is done. So the memory a compile needs grows with the names and messages in the program, not with the size of its files: whitespace takes no memory at all.
- The queue, the set of files and the list of modules belong to the compiler and are freed at the end of the compile.
- Every worker allocates with the allocator `compile` is given, so that allocator must be safe to use from several threads at once. `main.zig` gives it the process's general-purpose allocator, which is. Each tree is freed by `compile` once every worker has finished, on the thread that called it.
- The resolver's tables, the set of names per module and the function each call names, belong to the compiler and are freed once the code generator is done.
- The code generator works out the file size before it writes anything, makes one allocation of exactly that size and returns it. `main.zig` frees it after writing the file.
- When the program has an error, the path in the error report is a copy that belongs to `main.zig`, which frees it after printing the error.

## Errors

The tokenizer, the parser and the resolver report every error in the program the same way. Each fills in a `Diagnostic` with the line and column of the problem and a message, then returns `error.InvalidSyntax` for a syntax error or `error.InvalidProgram` for an error the resolver finds. The compiler pairs the `Diagnostic` with the module it is in. `compile` then fills in an `ErrorReport` with a copy of that module's path, the line and column and the message, because the modules are freed before it returns. `main.zig` prints `<file>:<line>:<column>: <message>` and frees the path.

An error in one file does not stop the workers loading the others, because an error in a file earlier in load order may still be on its way. When loading is over, the compiler reports the error of the module that comes first in load order, and within that module the error that comes first in the file. A module whose parse fails has no imports after the error, so the load order up to that module is the same in every run. The first error stops the compile, so the resolver runs only when every module loaded.

When the file opener cannot open or read an imported file, the compiler reports it the same way, at the module path of the first import of that file in load order, and returns `error.InvalidProgram`. When the entry file itself cannot be opened or read, no import points at it, so `compile` returns `error.EntryFileNotFound` or `error.EntryFileUnreadable` and `main.zig` reports it with the entry path. Running out of memory is the only other error the library returns. `main.zig` also reports an executable it cannot write.

A file can be any size, because it is never held whole and lines and columns are 64-bit numbers. The executable has a limit: every `call` and every jump to the failure code is a 32-bit signed displacement, so the executable must stay under 2 GiB. The code generator works out its size before writing it, and when a statement would take it past the limit, it reports an error at that statement and returns `error.InvalidProgram`. A function ends with a `ret` that no statement stands for, so when that `ret` would take it past, the error points at the function's name.

## The executable

The code generator encodes the machine code and writes a static Linux x86_64 ELF executable itself, as Zig's own x86_64 backend and ELF linker do. The instruction encodings follow the table in Zig's `src/codegen/x86_64/encodings.zon`, and the headers use the `std.elf` types that Zig's ELF linker fills in.

The file is laid out in this order:

| Part | What it is |
| --- | --- |
| ELF file header | Names the file as an x86_64 executable and gives the entry address. |
| Program header | Maps the whole file into memory at address `0x400000`, readable and executable. |
| Failure code | Calls `exit_group(1)`. |
| Entry code | Calls the function the entry call names. The entry address is the start of this code. |
| Success code | Calls `exit_group(0)`. The entry code runs into it when the call returns. |
| Function code | One block per function in every module, in load order and then declaration order. Each block has one piece of code per statement, in order, then a `ret`. A `console.log` statement is a write block: it calls `write` on standard output, then jumps to the failure code unless the call returned the full byte count. A function call statement is a `call` to the start of the named function's block. |
| Strings | Each message followed by a line feed, in the order of the `console.log` statements in the function code. |

When the executable runs, control moves through the code like this. `examples/functions.js` starts at its entry code, calls `main`, and `main` calls `greet` and `finish`, each of which returns to the statement after its call.

```mermaid
flowchart TB
    entry(["Kernel starts the process at the entry address"]) --> entry_code["Entry code<br>call main"]
    entry_code --> function_block["Function block<br>write blocks and calls, in order"]
    function_block -- "call" --> other_function["Another function block"]
    other_function -- "ret" --> function_block
    function_block -- "ret" --> success["Success code<br>exit_group(0)"]
    function_block -- "a write fails" --> failure["Failure code, first in the file<br>exit_group(1)"]
    other_function -- "a write fails" --> failure
```

The design choices that keep the code generator simple:

- **One segment for everything.** The code and the strings are only read and executed, never written, so one readable and executable segment holds both, and a file offset maps to `0x400000` plus that offset.
- **Absolute addresses.** The executable always loads at `0x400000`, so the code loads each string's address as a 64-bit constant.
- **Fixed-size code blocks.** Every write block, call, `ret` and exit block has a known size. The code generator works out where each function's block and the strings start before writing any code, so it writes each string address and each call's offset in one pass.
- **`call` and `ret` for functions.** A call pushes its return address on the stack the kernel gives the process, and `ret` pops it. A function that calls itself, directly or through others, pushes a return address for every call that has not returned. The language has no conditions yet, so such a function never returns: the stack grows until it reaches the process's stack size limit, and the kernel ends the process with `SIGSEGV`. The executable does not check the stack itself. A failed write jumps straight to the failure code from any depth, because `exit_group` ends the process whatever is on the stack.
- **Every function written once.** Each function gets one block, whether the program calls it or not, and every call to it uses that block. Two modules that import the same function call the same block.
- **Failure code first.** Each write block's jump to the failure code goes backwards to an address that is already known, so no jump is filled in later.
- **One check per write.** A failed `write` returns a negative error number and a short write returns a smaller count, so one comparison with the expected count catches both.
- **`exit_group` to end.** Zig's start code ends a process with `exit_group` too.

## Testing

- **Unit tests.** Each library file has its tests beside it in a file of the same name ending in `.test.zig`. The encoder and code generator tests compare bytes with the encoding an assembler gives for each instruction. The ELF header test reads the headers back with `std.elf`'s own reader. Every function that allocates has a test that fails each of its allocations in turn and checks no memory leaks.
- **Smoke tests.** Each example has a smoke test that compiles it, runs the result and checks its output and exit codes, including the failure exit when standard output is `/dev/full`. `scripts/test-hello-world.sh` covers `examples/hello.js`. Every other example has its own `scripts/test-<example>.sh`, which checks that its `console.log` lines come out in the expected order, using the shared steps in `scripts/smoke-test-lib.sh`, so a new example needs only a short script. The recursion test runs its executable with a small stack size limit, checks the lines it printed and checks that the kernel ended it with `SIGSEGV`.
- **Module loading.** The unit tests compile programs from a table of files in memory, through the same file opener interface `main.zig` uses, so imports, missing files, cycles of imports and every resolver error are tested without touching the disk. The in-memory files hand out their bytes a few at a time, so every token is tested across the edge of a read.
- **Parallel loading.** A unit test compiles a program whose entry module imports two files, with an in-memory opener that will not finish reading the first file until the second has been opened, so the test passes only when two workers load at once. Other unit tests compile the same program with `--parallel` 1 and with more, and with the files finishing in different orders, and check that the executables and the reported errors are the same.
- **Streaming.** `scripts/test-large-file.sh` compiles a generated entry module and imported module far larger than the memory the compiler is allowed to use, and checks the executable's output and the compiler's peak memory. `scripts/test-many-modules.sh` compiles `examples/many-modules/main.js`, whose entry module imports many modules that share one more, with different `--parallel` counts and checks that every compile writes the same bytes.
- **Every function directly.** Every function but `main`, the private helpers included, has tests of its own that call it directly, as well as running under the tests of the functions that call it.
- **Coverage.** `scripts/test-coverage.sh` runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. The compile covers `main`, which a unit test cannot call because it ends the process. `build.zig` builds both binaries with the LLVM backend, because kcov reads the line tables LLVM writes.
- **Performance.** Each `scripts/perf-*.sh` test compiles a generated program, or an example, with the optimized compiler and fails when the compile time or peak memory is above its target. [performance.md](performance.md) lists the targets. `scripts/test-performance.sh` runs them one at a time.
- **CI.** The [Test Compiler workflow](workflows/test-compiler.md) runs the unit tests, the smoke tests, the coverage check and the performance tests, each in its own job, on every push to `main` and on pull requests. The scripts it calls write an overview of each suite to the run page, the same overview they print in a local run.
