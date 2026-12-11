# How jsn works

This doc is for someone about to change the compiler. It covers how the parts fit together and why they are built the way they are. The language itself is defined in [language.md](language.md).

## The pipeline

`main.zig` is the entry point. It reads the source file, calls the compiler library in `src/lib/` and writes the executable file. The library works only on bytes in memory, so the unit tests can call every part of it without files or processes.

The compiler runs three stages in order, as Zig's own compiler does:

```mermaid
flowchart LR
    source_file[/"hello.js"/] --> main["main.zig<br>reads the file"]
    main -- "source bytes" --> tokenizer["Tokenizer"]
    tokenizer -- "tokens" --> parser["Parser"]
    parser -- "syntax tree" --> code_generator["Code generator"]
    code_generator -- "executable bytes" --> main_write["main.zig<br>writes the file"]
    main_write --> executable_file[/"hello"/]
    tokenizer -. "syntax error" .-> report["main.zig<br>prints file:line:column"]
    parser -. "syntax error" .-> report
```

1. **Tokenizer.** It reads the source one token at a time and returns the list of tokens, ending with an end-of-file token. A token holds its kind and the start and end offsets of its bytes in the source, and its text is read back from the source when needed. This is how Zig's tokenizer works, and it keeps every string in the source buffer.
2. **Parser.** It is a recursive descent parser with one function for each grammar rule in [language.md](language.md). It reads the tokens and builds the abstract syntax tree in `ast.zig`. The grammar has no nested rules, so the parse functions call each other but never recurse.
3. **Code generator.** It walks the tree and writes the whole executable file into one buffer: ELF headers, machine code and strings.

## Memory

```mermaid
flowchart TB
    source["Source buffer<br>owned by main.zig"]
    tokens["Token list<br>owned by the compiler, freed after parsing"]
    tree["Syntax tree<br>owns the list of console.log calls, freed after code generation"]
    executable["Executable buffer<br>owned by main.zig after code generation"]
    tokens -. "offsets into" .-> source
    tree -. "names and messages are slices of" .-> source
    tree -- "the code generator builds" --> executable
```

- The source buffer belongs to `main.zig` and outlives every stage. The tokens and the tree point into it, so the names and messages in the tree are slices of the source buffer.
- The token list belongs to the compiler and is freed once the parser is done.
- The tree owns one allocation, the list of `console.log` calls, and is freed once the code generator is done.
- The code generator works out the file size before it writes anything, makes one allocation of exactly that size and returns it. `main.zig` frees it after writing the file.

## Errors

The tokenizer and the parser report every syntax error the same way. They fill in a `Diagnostic` with the byte offset of the problem and a message, then return `error.InvalidSyntax`. `main.zig` turns the offset into a line and column and prints `<file>:<line>:<column>: <message>`. The first error stops the compile.

Running out of memory is the only other error the library returns. `main.zig` reports files it cannot read or write, and source files over the 1 MiB limit. The limit keeps every offset and size in a 32-bit integer.

## The executable

The code generator encodes the machine code and writes a static Linux x86_64 ELF executable itself, as Zig's own x86_64 backend and ELF linker do. The instruction encodings follow the table in Zig's `src/codegen/x86_64/encodings.zon`, and the headers use the `std.elf` types that Zig's ELF linker fills in.

The file is laid out in this order:

| Part | What it is |
| --- | --- |
| ELF file header | Names the file as an x86_64 executable and gives the entry address. |
| Program header | Maps the whole file into memory at address `0x400000`, readable and executable. |
| Failure code | Calls `exit_group(1)`. |
| Write code | One block per `console.log` call. It calls `write` on standard output, then jumps to the failure code unless the call returned the full byte count. |
| Success code | Calls `exit_group(0)`. The entry address is the start of the first write block, or of the success code when there is none. |
| Strings | Each message followed by a line feed, in call order. |

When the executable runs, control moves through the code like this. The example program has one write block; a program with more `console.log` calls has one write block for each, in order.

```mermaid
flowchart TB
    entry(["Kernel starts the process at the entry address"]) --> write_block["Write block<br>write(1, message, byte count)"]
    write_block --> check{"Did write return<br>the full byte count?"}
    check -- "yes" --> success["Success code<br>exit_group(0)"]
    check -- "no" --> failure["Failure code, first in the file<br>exit_group(1)"]
```

The design choices that keep the code generator simple:

- **One segment for everything.** The code and the strings are only read and executed, never written, so one readable and executable segment holds both, and a file offset maps to `0x400000` plus that offset.
- **Absolute addresses.** The executable always loads at `0x400000`, so the code loads each string's address as a 64-bit constant.
- **Fixed-size code blocks.** Every write block and every exit block has a known size. The code generator works out where the strings start before writing any code, so it writes each string address in one pass.
- **Failure code first.** Each write block's jump to the failure code goes backwards to an address that is already known, so no jump is filled in later.
- **One check per write.** A failed `write` returns a negative error number and a short write returns a smaller count, so one comparison with the expected count catches both.
- **`exit_group` to end.** Zig's start code ends a process with `exit_group` too.

## Testing

- **Unit tests.** Each library file has its tests beside it in a file of the same name ending in `.test.zig`. The encoder and code generator tests compare bytes with the encoding an assembler gives for each instruction. The ELF header test reads the headers back with `std.elf`'s own reader. Every function that allocates has a test that fails each of its allocations in turn and checks no memory leaks.
- **Smoke test.** `scripts/test-hello-world.sh` compiles `examples/hello.js`, runs the result and checks its output and exit codes, including the failure exit when standard output is `/dev/full`.
- **Coverage.** `scripts/test-coverage.sh` runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. The compile covers `main`, which a unit test cannot call because it ends the process. `build.zig` builds both binaries with the LLVM backend, because kcov reads the line tables LLVM writes.
