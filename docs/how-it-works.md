# How jsn works

This doc is for someone about to change the compiler. It covers how the parts fit together and why they are built the way they are. The language itself is defined in [language.md](language.md).

## The pipeline

`main.zig` is the entry point. It reads the entry file, calls the compiler library in `src/lib/` and writes the executable file. The library works only on bytes in memory, so the unit tests can call every part of it without files or processes. When the library needs an imported module, it asks a file reader that `main.zig` passes in. `main.zig` passes one that reads from disk, and the unit tests pass one that serves files from a table in memory.

The compiler loads modules, then runs two more stages in order, as Zig's own compiler does:

```mermaid
flowchart LR
    source_file[/"main.js"/] --> main["main.zig<br>reads the entry file"]
    main -- "source bytes" --> tokenizer["Tokenizer"]
    tokenizer -- "tokens" --> parser["Parser"]
    parser -- "module paths" --> reader["File reader<br>from main.zig"]
    reader -- "source bytes of<br>each imported file" --> tokenizer
    parser -- "one syntax tree<br>per module" --> resolver["Resolver"]
    resolver -- "resolved program" --> code_generator["Code generator"]
    code_generator -- "executable bytes" --> main_write["main.zig<br>writes the file"]
    main_write --> executable_file[/"main"/]
    tokenizer -. "error" .-> report["main.zig<br>prints file:line:column"]
    parser -. "error" .-> report
    resolver -. "error" .-> report
```

1. **Loading.** The compiler tokenizes and parses the entry module, then each module it imports, then each module those import, until every module is loaded. It resolves each module path against the directory of the module that imports it and normalizes the result, and it keeps a table from normalized path to module, so each file is loaded once and a cycle of imports ends.
   - **Tokenizer.** It reads one module's source one token at a time and returns the list of tokens, ending with an end-of-file token. A token holds its kind and the start and end offsets of its bytes in the source, and its text is read back from the source when needed. This is how Zig's tokenizer works, and it keeps every string in the source buffer.
   - **Parser.** It is a recursive descent parser with one function for each grammar rule in [language.md](language.md). It reads the tokens and builds the abstract syntax tree in `ast.zig` for one module. It parses the entry module as an `entry_module` and the others as an `imported_module`. It collects the imports into one list per module wherever they stand in the file, so the later stages never depend on where an import was. The grammar has no nested rules, so the parse functions call each other but never recurse.
2. **Resolver.** It builds each module's set of names from its function declarations and imports, and reports a name that appears twice. It checks that each imported name is an exported function of the imported module, and points each call, the entry call included, at the function it names in whichever module declares it.
3. **Code generator.** It walks the resolved program and writes the whole executable file into one buffer: ELF headers, machine code and strings.

## Memory

```mermaid
flowchart TB
    source["Source buffer per module<br>entry file owned by main.zig, imported files owned by the compiler"]
    tokens["Token list per module<br>owned by the compiler, freed after that module is parsed"]
    tree["Syntax tree per module<br>owns its lists of imports, functions and statements, freed after code generation"]
    executable["Executable buffer<br>owned by main.zig after code generation"]
    tokens -. "offsets into" .-> source
    tree -. "names, paths and messages are slices of" .-> source
    tree -- "the code generator builds" --> executable
```

- Each module's source buffer outlives every stage. The entry file's buffer belongs to `main.zig`. Each imported file's buffer comes from the file reader and belongs to the compiler, which frees it at the end of the compile. The tokens and the tree point into the buffer, so the names, paths and messages in the tree are slices of it.
- Each module's token list belongs to the compiler and is freed once the parser is done with that module.
- Each module's tree owns its lists of imports, functions and statements, and is freed once the code generator is done.
- The resolver's tables, the set of names per module and the function each call names, belong to the compiler and are freed once the code generator is done.
- The code generator works out the file size before it writes anything, makes one allocation of exactly that size and returns it. `main.zig` frees it after writing the file.
- When the program has an error, the path in the error report is a copy that belongs to `main.zig`, which frees it after printing the error.

## Errors

The tokenizer, the parser and the resolver report every error in the program the same way. Each fills in a `Diagnostic` with the byte offset of the problem in the module's source and a message, then returns `error.InvalidSyntax` for a syntax error or `error.InvalidProgram` for an error the resolver finds. The compiler pairs the `Diagnostic` with the index of the module it is in. `compile` then fills in an `ErrorReport` with a copy of that module's path, the line and column of the offset and the message, because the modules and their sources are freed before it returns. `main.zig` prints `<file>:<line>:<column>: <message>` and frees the path. The first error stops the compile.

When the file reader cannot read an imported file, or the file is over the 1 MiB limit for one file, the compiler reports it the same way, at the module path in the import, and returns `error.InvalidProgram`. It does the same when an imported file takes the program over the 64 MiB limit for all its files together. Running out of memory is the only other error the library returns. `main.zig` reports an entry file it cannot read, an entry file over the limit and an executable it cannot write.

The limit for one file keeps every offset and size in a module in a 32-bit integer. The limit for the whole program keeps the executable under 2 GiB, so every `call` and every jump to the failure code fits the 32-bit signed displacement of its instruction.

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
- **Module loading.** The unit tests compile programs from a table of files in memory, through the same file reader interface `main.zig` uses, so imports, missing files, cycles of imports and every resolver error are tested without touching the disk.
- **Every function directly.** Every function but `main`, the private helpers included, has tests of its own that call it directly, as well as running under the tests of the functions that call it.
- **Coverage.** `scripts/test-coverage.sh` runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. The compile covers `main`, which a unit test cannot call because it ends the process. `build.zig` builds both binaries with the LLVM backend, because kcov reads the line tables LLVM writes.
- **CI.** The [Test Compiler workflow](workflows/test-compiler.md) runs the unit tests, the smoke tests and the coverage check, each in its own job, on every push to `main` and on pull requests. The scripts it calls write an overview of each suite to the run page, the same overview they print in a local run.
