# What is in a jsn binary

jsn produces three kinds of binary: the compiler itself, the runtime library images built into the compiler, and the executables it writes for a JavaScript or TypeScript program. This doc says what goes into each one, how each is laid out, and how each differs between the five targets. [executables.md](executables.md) explains the linker, the startup stub and the platform layer that produce this layout, for someone about to change them; this doc describes the result.

Every number here was measured on commit `5b880e6` (17 December 2026), with Zig 0.16.0 on x86-64 Linux; the compiler's builds for the other four platforms are from `c6d745b`, an hour earlier. The compiler was built for all five targets with `zig build -Dtarget=<target> -Doptimize=ReleaseFast`, and three small programs were compiled for all five targets with `jsn --target`, because jsn writes every format itself and needs no other tool to cross-compile. The files were then read with `readelf`, `llvm-objdump --macho` and `llvm-readobj`. Only the x86-64 Linux files were run here; the other four targets were inspected, not run, and their run-time behaviour rests on the code and on CI, which runs every smoke test on a runner of each target. Sizes change as the runtime grows, so treat them as a snapshot and [How to check](#how-to-check) as the way to get today's.

**What changed since.** On 27 December 2026 the linker stopped placing the runtime whole. jsn now holds a package of the runtime for each processor, and an executable gets only the parts its program reaches, as [tree-shaking.md](tree-shaking.md) explains. So where this doc says that an executable holds the whole runtime, every Node.js module and the runtime image's ELF header, `.dynsym` and `.rela.dyn`, that is no longer so, and `console.log("hello")` is 0.68 to 0.93 MB, not 6.2 to 6.9 MB. The rest of the layout, the segments' permissions and the differences between the targets still hold. The sizes here wait to be measured again.

| Binary | Built by | Format | Example size |
| --- | --- | --- | --- |
| The compiler, `bin/jsn` | Zig, from `src/main.zig` and `src/lib/` | the host's own: ELF, Mach-O or PE | 1.5 to 1.8 MB of code and data (see [The compiler](#the-compiler)) |
| The runtime library images, `jsn-runtime-x86_64` and `jsn-runtime-aarch64`, built into `bin/jsn` | Zig, from `src/runtime/` | freestanding, position-independent ELF, on every host | 6.66 MB and 5.93 MB |
| A generated executable | jsn's own linker | static ELF, signed Mach-O or PE32+, by target | 6.2 to 6.9 MB for `console.log("hello")` |

```mermaid
flowchart LR
    subgraph install["bin/jsn, one self-contained file"]
        compiler["parser, lowering, code generation, linker"]
        rtx["jsn-runtime-x86_64 image"]
        rta["jsn-runtime-aarch64 image"]
    end
    source["program.js / .ts"] --> compiler
    rtx -- "linked in,<br>for an x86-64 target" --> compiler
    rta -- "linked in,<br>for an aarch64 target" --> compiler
    compiler --> exe["executable<br>program code + startup stub + whole runtime for its processor"]
```

## The compiler

`bin/jsn` holds the tokenizer, both parsers, scope analysis, lowering, the two code generators, the linker and the four format writers. It also carries both runtime library images, as data: `src/runtime-libraries.zig` embeds them, and `__run_runtime_library_of` in `src/main.zig` picks the target processor's. So `bin/jsn` is one self-contained file that needs no other file beside it, as [CLAUDE.md](../CLAUDE.md) requires, and it can be copied alone anywhere; [test-self-contained-compiler.sh](../scripts/test-self-contained-compiler.md) checks this. The compiler never runs the runtime code it carries: the images are bytes that the linker copies into the executables it writes.

Both runtime library images are built into every compiler, whatever the host, so any jsn can write an executable for any of the five targets. The images are byte for byte the same whichever host builds them, because they are built for `freestanding`. The sizes in the table below were measured before the images were built into the compiler, so each compiler file is now larger by the two images: 14,163,552 bytes for x86_64 and 12,600,760 bytes for aarch64 on 27 December 2026, about 26.8 MB together.

The compiler is an ordinary Zig program and takes the host's format, with Zig's defaults:

| Host | Format | Linking and system libraries | Debug info | Signed | Size (ReleaseFast, 17 December) |
| --- | --- | --- | --- | --- | --- |
| x86-64 Linux | static ELF executable, linked at `0x1000000`, with a TLS segment | no C library, no dynamic loader: Zig's standard library makes raw system calls | DWARF and `.symtab` in the file: 7.4 MB of the 9.1 MB file is debug info | no | 9.1 MB file, about 1.5 MB loaded (1.23 MB `.text`, 0.23 MB `.rodata`) |
| aarch64 Linux | static ELF, as above, on 64 KiB pages | as above | in the file | no | 9.4 MB file |
| x86-64 macOS | Mach-O, position independent, minimum macOS 13.0 | `/usr/lib/libSystem.B.dylib` through dyld, 104 functions | left in Zig's object files, none in the binary | no | 1.6 MB |
| aarch64 macOS | as above | as above | as above | ad-hoc, by Zig's linker, as Apple silicon requires | 1.5 MB |
| x86-64 Windows | PE32+ console program, `DYNAMIC_BASE`, `HIGH_ENTROPY_VA`, `NX_COMPAT`, 16 MiB stack reserve | `ntdll.dll` and `kernel32.dll`, 61 functions, no C runtime DLL | a separate `jsn.pdb` (5.7 MB) named by a CodeView debug directory | no | 1.8 MB |

A Debug build (plain `zig build`) is about three times the code: 3.56 MB of `.text` on x86-64 Linux. `zig build` without `-Dtarget` builds for the host's own processor model, so a compiler built on one machine may use instructions an older machine lacks; CI builds each platform's compiler on that platform's runner.

Cross-building the whole install step for aarch64 macOS from Linux fails at the runtime's unit test binary (`jsn-runtime-tests`), which Zig links against x86-64-only `$INODE64` libSystem symbols; the compiler, `measure` and `jsn-tests` build. CI builds on a Mac, where this does not arise.

## The runtime library images

`build.zig` compiles `src/runtime/runtime.zig` once per processor (`add_runtime_images`), not once per operating system, with these settings:

| Setting | Value | Why |
| --- | --- | --- |
| Target | `x86_64-freestanding-none` with the baseline processor, or `aarch64-freestanding-none` with the generic processor and x18 reserved | the same file serves Linux, macOS and Windows; macOS owns x18 |
| Optimization | what `-Doptimize` says: debug for plain `zig build`, which every test uses, and ReleaseSafe for the performance tests' build | the runtime is built the same way as the compiler, so the tests test debug code (CLAUDE.md, "Debug builds for every test") |
| Linkage | static, position-independent executable (`pie`, `pic`) | the linker can place it at any address |
| Entry | `jsn_runtime_start` | the function the startup stub calls |
| Threads | `single_threaded` | no thread-local storage |
| Stack protector, red zone, unwind tables | off | no TLS canary to read; the runtime switches stacks; nothing unwinds |
| Stack checking | on for x86-64, off for aarch64 | a large runtime frame touches each of its pages in order, so the guard page of a Windows stack grows it instead of being jumped over; Zig refuses stack checking on aarch64, which has no Windows target |
| Symbols | stripped (no DWARF, no `.symtab`), but `rdynamic` | every exported function stays in `.dynsym` by name |
| Sections | one section per function and data item, unreferred sections dropped | code and data the image never reaches take no room in the file |

### What is in it

The runtime is the whole of jsn at run time: the value model, objects, the garbage collector, the event loop and coroutines, every ECMAScript built-in, `Intl` with English data and node's 418 time zones, Temporal, the regular expression engine, the Unicode tables, every built-in Node.js module (`fs`, `crypto`, `stream`, `url`, `util` and the rest in [node-modules.md](node-modules.md)), and the platform layers for all three operating systems. None of it is JavaScript source: the Node.js modules and every table are Zig, compiled to machine code and data (the last `.js` files in `src/node/` were removed in `5b880e6`, and nothing in `src/` uses `@embedFile`). No C library is linked in, and the runtime imports nothing.

A build with the same settings but not stripped gives a rough split of the 5.1 MB of code by area, from the symbol names. Zig puts many tables in anonymous symbols, so the read-only data cannot be split as well:

| Area | Code | Data |
| --- | --- | --- |
| Core runtime and ECMAScript built-ins | about 2.4 MB | |
| Node.js modules | about 1.7 MB | |
| `Intl` (formatters and English data) | about 0.3 MB | about 0.1 MB named, more in anonymous tables |
| Temporal | about 0.2 MB | |
| RegExp engine | about 0.1 MB | |
| Unicode tables | | about 0.1 MB |
| Platform layers (shared, Linux, macOS, Windows) | about 0.06 MB | about 0.06 MB |
| Zig standard library and anonymous tables | about 0.3 MB | about 0.9 MB |

Because there is one runtime per processor, an x86-64 Windows executable carries the Linux and macOS platform layers too, and every executable carries every Node.js module and the whole `Intl` data whether the program uses them or not. [tree-shaking.md](tree-shaking.md) is the design for leaving out what a program cannot reach.

### How it is laid out

The x86-64 file (the aarch64 one has the same sections, on 64 KiB pages):

| Segment | Sections | Size | Flags |
| --- | --- | --- | --- |
| 1 | ELF header, `.dynsym`, `.gnu.hash`, `.hash`, `.dynstr`, `.rela.dyn`, `.rodata` | 1.24 MB, of which `.rela.dyn` is 281 KB and `.rodata` 0.95 MB | R |
| 2 | `.text` | 5.14 MB (aarch64: 4.42 MB) | R E |
| 3 | `.data.rel.ro`, `.dynamic` | 228 KB | RW (a RELRO segment) |
| 4 | `.data`, `.bss` | 55 KB in the file, 65 KB in memory | RW |

- **Exports.** `.dynsym` has 114 functions, all global and all named `jsn_`: `jsn_runtime_start` and the 113 functions compiled code calls (100 from `exports.zig`, 11 from `exports-elements.zig`, one each from `bigint-exports.zig` and `regexp-exports.zig`). [runtime-abi.md](runtime-abi.md) explains them.
- **Imports.** None: no undefined symbol, no `DT_NEEDED`, no interpreter.
- **Relocations.** 11,715, every one `R_X86_64_RELATIVE` or `R_AARCH64_RELATIVE`, the only kind the linker accepts (`runtime-image.zig`). They are the pointers in the runtime's tables, and every one of them is in `.data.rel.ro`.
- **Not in it.** No debug info, no `.symtab`, no `.eh_frame`, no TLS, no `PT_INTERP`. The stack header asks for no execute permission.

## A generated executable

### What goes in

| Part | Where it comes from | Size for `console.log("hello")` on x86-64 Linux |
| --- | --- | --- |
| Format headers | the format writer | 288 bytes (ELF) to 4 KiB (PE) |
| Linker read-only data: module paths, export names, each module's list of static imports | the linker | a few hundred bytes |
| Each module's read-only data: string constants, number constants, templates | lowering | a few hundred bytes |
| Startup stub | `startup-stub.zig` | 40 bytes on x86-64 Linux, more on Windows |
| Each module's machine code | the backend | a few KB |
| The runtime library for the target's processor, whole | the `jsn-runtime-<processor>` image built into the compiler | 6.4 MB on x86-64 |
| ProgramInfo, module and export records | the linker | under 2 KB |
| Import table | macOS `__got`, Windows import data | none on Linux, 680 bytes on macOS, a few KB on Windows |
| Relocation table | macOS only | 94 KB (the runtime's 11,715 slots and the program's own) |
| Each module's writable data and the global cells | lowering and the linker | under 1 KB; the cells take no room in the file |
| Code signature | macOS only | about 50 KB |

What a program adds is small beside the runtime. A program pulls in every module it reaches, including the native Node.js modules it imports and their internal helper modules: the hello program written as a script has 3 modules (the entry, `node:internal/commonjs`, which wraps a CommonJS module, and `node:path`, which that wrapper imports), the same line in an `.mjs` file has 1, and a program that imports `node:path`, `node:fs` and `node:crypto` has 38. Those built-in modules are small glue whose bodies call `jsn_native_module_evaluate`; their real code is already in the runtime.

Nothing in an executable is JavaScript source. `Function.prototype.toString` of a compiled function gives `function g() { [native code] }`, `eval("...")` with a literal is a compile error, and indirect `eval` and `new Function("...")` throw `EvalError` when they run, as [CLAUDE.md](../CLAUDE.md) requires. No compiler code is in an executable either.

An executable does carry the absolute path of every source module it was compiled from, as the module's path in its ModuleInfo record. So the same source compiled in another folder or on another machine gives different bytes, and the paths of the build machine are visible in the file. Compiled twice from the same path, the output is byte for byte the same on every target: the PE timestamp is 0 and the Mach-O UUID is a hash of the file's contents.

### How it is laid out

Every executable has the same layout from its base address, whatever the format, and a file offset is the distance from the base address, so the file reads like memory:

```mermaid
flowchart TB
    subgraph text["Segment 1: text, read and execute"]
        direction TB
        h["format headers"] --> lr["linker read-only data"] --> mr["each module's read-only data"] --> stub["startup stub"] --> code["each module's code"] --> rt["on the next page: the runtime file from its ELF header to the end of its .text"]
    end
    subgraph rtdata["Segment 2: runtime data, read and write"]
        rw["the runtime's .data.rel.ro, .dynamic, .data and .bss, with every relocated slot patched for where the runtime landed"]
    end
    subgraph data["Segment 3: data, read and write"]
        direction TB
        imp["imports (macOS, Windows)"] --> pi["ProgramInfo, ModuleInfo, ExportInfo"] --> rel["relocation table (macOS)"] --> md["each module's writable data"] --> g["global cells, zero, not in the file"]
    end
    text --> rtdata --> data
```

`plan_layout` in `linker.zig` computes this. The read-only data comes before the startup stub so that, on aarch64, only code lies between the stub and the end of the runtime's code, the span a `bl` must reach. (The comment at the top of `linker.zig` still lists the read-only data after the code; `plan_layout` is what the linker does.)

The runtime is placed whole: its first segment goes in from its very first byte, so every executable, Mach-O and PE included, contains the runtime's ELF header, its `.dynsym` and its 281 KB of `.rela.dyn`. The linker reads those at compile time to find the `jsn_` functions and patch the relocated slots; nothing reads them when the program runs. They are about 290 KB of every executable that a future linker could leave out.

The segment sizes for the hello program show what changes between targets:

| Target | File | Text | Runtime data | Data | Other |
| --- | --- | --- | --- | --- | --- |
| x86-64 Linux | 6.69 MB | 6.39 MB | 291 KB in the file, 296 KB in memory | 1.7 KB in the file, 4 KB in memory | |
| aarch64 Linux | 6.23 MB | 5.83 MB | 356 KB, 384 KB | 1.7 KB, 64 KB | |
| x86-64 macOS | 6.85 MB | 6.39 MB | 291 KB, 296 KB | 96 KB, 96 KB | `__LINKEDIT` 57 KB, mostly the signature; `__PAGEZERO` 4 GiB of address space, no file |
| aarch64 macOS | 6.41 MB | 5.83 MB | 356 KB, 384 KB | 96 KB, 128 KB | `__LINKEDIT` 53 KB |
| x86-64 Windows | 6.70 MB | 6.39 MB | 291 KB, 296 KB | 5 KB, 8 KB | |

aarch64 runtime data is larger than x86-64's because the runtime's two writable segments sit 64 KiB pages apart and the gap between them is copied. macOS data is larger because of the relocation table.

### Starting

The kernel or loader jumps to the startup stub, the stub calls `jsn_runtime_start` with six arguments (operating system, imports table, runtime base, ProgramInfo, arguments, environment), and the runtime applies the macOS slide, creates its state, links and evaluates the modules, runs the event loop and exits. Disassembling the x86-64 Linux stub shows exactly the sequence [executables.md](executables.md#starting-the-program) describes: `mov r8, rsp`, `xor ebp, ebp`, `and rsp, -16`, the six arguments, `call jsn_runtime_start`, `ud2`. The Windows stub first copies each DLL's import address table into one table with `rep movsq`, one copy per import directory entry.

### Linking, symbols and debug info

A jsn executable is linked once, by jsn, with nothing left for a linker to do later. There is no relocatable object, no static archive and no shared library. On Linux the file is fully static. On macOS and Windows the only dynamic linking is the operating system's own libraries, through an import table the startup stub hands to the runtime.

Executables have no debug info, no symbols for compiled functions or runtime functions, and no unwind tables (the runtime is built without them). A Linux executable has no section headers at all, a macOS executable's symbol table lists only its imports, and a Windows executable has no symbols, no debug directory and no PDB. A native debugger or profiler sees only addresses.

## Differences per platform

| | x86-64 Linux | aarch64 Linux | x86-64 macOS | aarch64 macOS | x86-64 Windows |
| --- | --- | --- | --- | --- | --- |
| Format | ELF64 `ET_EXEC`, no section headers | same | Mach-O `MH_EXECUTE`, `MH_PIE` | same | PE32+, console subsystem 6.0 |
| Loads at | `0x400000`, fixed | `0x400000`, fixed | anywhere, linked at `0x100000000` | same | `0x140000000`, fixed |
| Page size the file is laid out in | 4 KiB | 64 KiB | 4 KiB | 16 KiB | 4 KiB in memory, 512-byte file alignment |
| Segments | 3 `PT_LOAD` and `PT_GNU_STACK` | same | `__PAGEZERO`, `__TEXT`, `__RTDATA`, `__DATA`, `__LINKEDIT` | same | `.text`, `.rtdata`, `.data` |
| System interface | raw system calls (`syscall`) | raw system calls (`svc #0`) | 85 `libSystem.B.dylib` functions, weak imports bound by dyld into `__got` | same | 68 functions from `kernel32.dll`, `bcryptprimitives.dll`, `advapi32.dll`, `ntdll.dll` and `iphlpapi.dll` |
| C library | none | none | libSystem (macOS's libc), dynamic | same | none: no CRT, only Win32 and `ntdll` |
| Dynamic loader | none | none | `/usr/lib/dyld` | same | the Windows loader |
| Relocated at load time | no | no | yes: the runtime adds the slide to every slot in the relocation table | same | no: no base relocations |
| Code signing | none | none | ad-hoc, linker-signed, SHA-256 per 4 KiB page, identifier `jsn-executable` | same, and required to run | none, checksum 0 |
| Main stack | the kernel's, 8 MiB by default (`ulimit -s`) | same | dyld's default, 8 MiB (`LC_MAIN` stack size 0) | same | 16 MiB reserved, 4 KiB committed, grown by the guard page |
| Local time zone | UTC | UTC | the machine's, through `localtime_r` | same | the machine's, through `SystemTimeToTzSpecificLocalTime` |
| Hello size | 6.69 MB | 6.23 MB | 6.85 MB | 6.41 MB | 6.70 MB |

### Linux

The executable is a static, non-PIE ELF file: three `PT_LOAD` segments, a `PT_GNU_STACK` header with read and write but not execute, and no `PT_INTERP`, `PT_DYNAMIC`, `PT_TLS` or `PT_GNU_RELRO`. `readelf -S` finds no sections, because the format writer (`elf-header.zig`) writes none. The aarch64 file uses 64 KiB pages, the largest aarch64 Linux kernel page, so one file loads on 4, 16 and 64 KiB kernels; that is why a tiny aarch64 program still has a 64 KiB data segment in memory. The runtime reaches the kernel through system calls in `platform-linux.zig`, with each processor's numbers.

### macOS

The executable is a position-independent Mach-O file for macOS 11.0 and later. `__PAGEZERO` reserves the low 4 GiB with no access, so a null or truncated pointer faults. `__TEXT` holds everything from the headers to the end of the runtime's code as one `__text` section, `__RTDATA` the runtime's writable data, `__DATA` the 85-entry `__got`, ProgramInfo and the relocation table, and `__LINKEDIT` the bind opcodes, the symbol and string tables and the code signature. The load commands are `LC_DYLD_INFO_ONLY` (binds only: no rebase, lazy bind or export info), `LC_SYMTAB`, `LC_DYSYMTAB`, `LC_LOAD_DYLINKER`, `LC_MAIN`, `LC_BUILD_VERSION` (minimum and SDK both 11.0), `LC_UUID`, `LC_LOAD_DYLIB` for `libSystem.B.dylib` and `LC_CODE_SIGNATURE`.

Because the file may load anywhere, the linker writes a relocation table of every slot holding an address, about 11,700 for the runtime plus the program's own, and `apply_relocations` adds the slide to each one before anything else runs. This table, about 94 KB, is why a macOS executable's data segment is larger than the others'.

The signature is one CodeDirectory in a SuperBlob, flags `CS_ADHOC | CS_LINKER_SIGNED`, SHA-256 hashes of every 4 KiB page before it (1,659 pages for the x86-64 hello, 1,553 for aarch64), no entitlements, no requirements and no certificate. It lets the file run on the Mac that compiled it; a downloaded copy needs signing again with a Developer ID, as [executables.md](executables.md#what-the-signature-leaves-out) explains.

LLVM 18's `llvm-objdump --bind` refuses the bind opcodes with `bad segIndex (too large)`, though the index they name, 3, is `__DATA`'s place among the load commands, which is what dyld reads. CI runs the executables on both Mac runners, so this looks like a limit of that tool rather than of the file, but it was not checked on a Mac here.

### Windows

The executable is a PE32+ console program whose headers fit in the first 512 bytes, with the first section at 4 KiB: the DOS header, PE signature, COFF header with `EXECUTABLE_IMAGE`, `LARGE_ADDRESS_AWARE` and `RELOCS_STRIPPED`, the optional header and three section headers. Each section's file offset equals its address less the base, so the file is laid out on 4 KiB boundaries too. The optional header sets `NX_COMPAT` and `TERMINAL_SERVER_AWARE`, a 16 MiB stack reserve with a 4 KiB commit and a 1 MiB heap reserve, and a timestamp and checksum of 0. Only the import directory and the import address table data directories are filled: no base relocations, exception table, debug directory, TLS directory or certificate table.

The import data has seven import directory entries in table order, `kernel32.dll` three times (14, 25 and 22 functions) and the others once, each name looked up with hint 0. The startup stub copies the seven address tables into one contiguous table the runtime indexes. There are no CRT imports: the runtime calls Win32 and `ntdll` functions directly.

### Memory protection

| | Linux | macOS | Windows |
| --- | --- | --- | --- |
| Code and read-only data | one read and execute segment: headers, constants and the runtime's read-only data are executable along with the code | `__TEXT`, `r-x` | `.text`, read and execute |
| Runtime's pointer tables (`.data.rel.ro`) | writable for the whole run: with no dynamic linker nothing makes them read-only after relocation | writable (`__RTDATA` `rw-`) | writable (`.rtdata`) |
| Program and runtime data | `rw-`, not executable | `rw-` | read and write, not executable |
| Stack | not executable (`PT_GNU_STACK`) | not executable | not executable (`NX_COMPAT`) |
| Address randomization of the image | no: fixed at `0x400000` | yes (`MH_PIE`) | no: `DYNAMIC_BASE` off, relocations stripped |
| Null page | the kernel's `mmap_min_addr` | 4 GiB `__PAGEZERO` | the low 64 KiB, and the image above 4 GiB |
| Coroutine stacks | 256 KiB with a 64 KiB `mprotect` guard | same, `mprotect` | same, `VirtualProtect` |

No memory is ever both writable and executable: the runtime never writes machine code or changes a mapping to executable, and imports no function that would. The runtime is built without stack protectors, and the executables set no control-flow integrity flags (no CET or CFG on x86-64, no BTI or pointer authentication on aarch64). On macOS the hardened runtime is off, because it needs a real signature. Heap chunks and coroutine stacks come from `mmap` or `VirtualAlloc` in 64 KiB units, as [stack-limits.md](stack-limits.md) and [garbage-collection.md](garbage-collection.md) explain.

## How to check

These commands give the facts above for any build. Build first with `zig build`.

```sh
# Compile one program for every target.
for t in x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows; do
  zig-out/bin/jsn --target "$t" hello.js "hello-$t"
done

# The runtime library: segments, sections, exports, relocations. zig build leaves the image it
# builds into the compiler in its cache.
image=$(find .zig-cache -name jsn-runtime-x86_64 -type f | head -n 1)
readelf -lSW "$image"
readelf --dyn-syms -W "$image"
readelf -rW "$image" | head

# Linux executables.
readelf -hlW hello-x86_64-linux

# macOS executables: load commands, imports.
llvm-objdump --macho --private-headers hello-aarch64-macos
llvm-nm -u hello-aarch64-macos

# Windows executables: headers, sections, imports.
llvm-readobj --file-headers --sections --coff-imports hello-x86_64-windows
```

On a Mac, `codesign -dvvv` shows the signature and `otool -l` the load commands; on Windows, `dumpbin /headers /imports` gives the same as `llvm-readobj`.
