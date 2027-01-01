# Executables and the platform layer

jsn writes a native executable for five targets: x86-64 Linux, macOS and Windows, and aarch64 Linux and macOS. The machine code for a processor is the same on every operating system, as [code-generation.md](code-generation.md) explains. What changes between operating systems is everything around it: the file format, how the program starts, and how the runtime reaches the operating system. This doc explains those three, for someone about to change them.

| Target | Format | Loads at | Page size | Reaches the system through |
| --- | --- | --- | --- | --- |
| x86-64 Linux | static ELF | `0x400000`, fixed | 4 KiB | raw system calls |
| aarch64 Linux | static ELF | `0x400000`, fixed | 64 KiB | raw system calls |
| x86-64 macOS | Mach-O, signed | anywhere (PIE), linked at `0x100000000` | 4 KiB | libSystem functions bound by dyld |
| aarch64 macOS | Mach-O, signed | anywhere (PIE), linked at `0x100000000` | 16 KiB | libSystem functions bound by dyld |
| x86-64 Windows | PE32+ console program | `0x140000000`, fixed | 4 KiB | kernel32.dll and bcryptprimitives.dll functions bound by the loader |

Windows on aarch64 is not a target: `target.zig` refuses it, and `startup-stub.zig` asserts it never sees it.

## Where the code is

In `src/lib`, the compiler side:

- `target.zig`: the five targets, and which processor and operating system each one is.
- `linker.zig`: lays the executable out, places the runtime image, patches every reference, writes ProgramInfo and calls the format writers.
- `executable.zig`: the executable as a list of byte runs at file offsets, which borrow bytes where nothing changes, and the segment description the format writers read.
- `elf-header.zig`, `macho-file.zig`, `macho-code-signature.zig` and `pe-file.zig`: the format writers.
- `startup-stub.zig`: the few instructions at the entry point.
- `os-imports.zig`: the library functions a macOS or Windows executable imports, in table order.
- `runtime-image.zig`: the runtime image the linker places: one read from an ELF executable, or, as every compile now makes, the image `runtime-shake.zig` makes from the runtime package ([tree-shaking.md](tree-shaking.md)).
- `runtime-pack.zig`: reads the runtime package built into the compiler, the runtime cut into nodes with their links and relocations.
- `runtime-shake.zig`: keeps the nodes a program reaches, lays them out and works out the patches of their relocations.
- `runtime-report.zig`: writes the listing of `jsn --runtime-parts`.

In `src/runtime`, the executable side:

- `runtime.zig`: `jsn_runtime_start`, which the startup stub calls.
- `program-info.zig`: the ProgramInfo record the linker writes, and the slide for macOS.
- `platform.zig`: the one interface the runtime uses to reach the operating system, with `platform-linux.zig`, `platform-macos.zig` and `platform-windows.zig` behind it.

`build.zig` builds the two runtime library images, one for x86_64 and one for aarch64, and builds both into the compiler: `src/runtime-libraries.zig` embeds them, and `add_runtime_libraries` in `build.zig` gives it the two images. So `zig-out/bin/jsn` is one self-contained file that compiles for every target with no other file beside it, as [CLAUDE.md](../CLAUDE.md) states, and it can be copied alone anywhere. When jsn compiles a program, `src/main.zig` takes the image of the target processor from the compiler's own file, through `RuntimeLibraries`, and links only that processor's library into the generated binary. The runtime is still compiled on its own, apart from the compiler. The generated binary holds the program's compiled code and the runtime library linked into it, and no compiler code.

## The runtime image

The runtime is now built into the compiler as a runtime package and shaken for each program, as [tree-shaking.md](tree-shaking.md) explains; this section describes the image the shaking replaced, which `runtime-image.zig` still reads, and the options both are compiled with.

The runtime is compiled once per processor, not once per target. `build.zig` builds `src/runtime/runtime.zig` for `freestanding` into a static, position-independent ELF executable, with the optimization `-Doptimize` gives the compiler: debug for plain `zig build`, which every test uses, and ReleaseSafe for the performance tests (CLAUDE.md, "Debug builds for every test"). That executable is the runtime library image, which the compiler carries inside itself: at compile time the compiler reads its headers, symbols, relocations and data from the copy in its own file, and the linker places its segments in the generated binary, so the library is linked in as native code and the generated binary needs no library file beside it when it runs. The options keep the code free of anything an operating system would have to supply:

- `single_threaded`, so there is no thread-local storage.
- No stack protector, because it reads its canary from thread-local storage.
- Stack checking on x86-64, so a runtime function whose frame is a page or more touches each page of its frame in order as it reserves it. Windows commits the main thread's stack one guard page at a time, and a frame reserved in one subtraction and first touched near its bottom would jump over the guard page and fault instead of growing the stack; the runtime has such frames, among them the 64 KiB copy buffers of `node:fs` and `node:zlib` and the wide path buffers of the Windows platform layer. Zig gives stack checking on x86-64 alone and refuses it on aarch64, which has no Windows target. Compiled code probes its own large frames the same way, as [code-generation.md](code-generation.md#frames-and-stack-probes) explains.
- No red zone, because the runtime switches stacks for coroutines.
- On aarch64, x18 reserved, because macOS owns it. On x86-64, the baseline processor.
- Stripped of debug information and `.symtab`, but with every `jsn_` function exported in `.dynsym`, so the linker can find each one by name.
- Each function and data item in a section of its own, with the sections no kept section refers to dropped (`discard_unused_sections` in `build.zig`, which the compiler and measure get too), so code and data the image never reaches take no room in the file the compiler holds through every compile.
- The entry point is `jsn_runtime_start`.

`runtime-image.zig` reads the image without copying it. It checks that the file is a 64-bit little-endian ELF executable for x86-64 or aarch64, reads the `PT_LOAD` segments in address order, builds a name-to-address map from `.dynsym` (or `.symtab` when the image is not stripped), and reads every relocation. Every relocation must be `R_X86_64_RELATIVE` or `R_AARCH64_RELATIVE` and name an 8-byte slot in a writable segment, because those are the only ones jsn can apply without a dynamic linker. Anything else makes `read_runtime_image` return `error.InvalidRuntimeImage`.

When the linker places the image, it borrows the bytes of each segment that has no relocated slot, and makes a patched copy of each one that does, with every slot set to the image's placed address plus its addend. The executable then holds the image as it will be in memory.

## The layout

Every executable has the same layout from its base address, whatever the format. A file offset in it is the same as the distance from the base address, so the file reads like memory.

```mermaid
flowchart TB
    subgraph text["text: read and execute"]
        direction TB
        headers["format headers"] --> rodata["linker read-only data, then each module's read-only data"] --> stub["startup stub"] --> code["each module's code, in load order"] --> rtcode["runtime image's read-only and executable segments, from the next page"]
    end
    subgraph rtdata["runtime: read and write"]
        rtw["runtime image's writable segments, with relocated slots patched"]
    end
    subgraph data["data: read and write"]
        direction TB
        imports["import table of the format"] --> info["ProgramInfo, module and export records"] --> reltable["relocation table, macOS only"] --> mdata["each module's writable data"] --> globals["global cells, which take no room in the file"]
    end
    text --> rtdata --> data
```

The runtime segment is there only when the image has a writable segment; otherwise the executable has two segments. The format writers name the segments for their format: `text`, `rtdata` and `data` on Linux, `__TEXT`, `__RTDATA` and `__DATA` on macOS, `.text`, `.rtdata` and `.data` on Windows.

Each segment starts on a page of the runtime image's alignment, which must be at least the format's page size. The startup stub and each module's code and data are aligned to the linker's block alignment inside their segment. The read-only data comes before the startup stub, so that on aarch64 only code lies between the stub and the end of the runtime's code, the span `bl` has to reach: a program's string literals and other constants never count toward its 128 MiB.

`plan_layout` computes every offset before anything is written, and `check_size_limits` rejects a program too big for the relocations the code uses (the limits are in [code-generation.md](code-generation.md#relocations)). `write_program` then fills in the parts: the runtime image, ProgramInfo, the relocation table, each module's code and data with every reference patched, the startup stub, and last the format's own headers.

The executable is held as parts, not one buffer. A part either borrows bytes that outlive it, such as the runtime image's code, or owns a buffer. Gaps between parts are zeros. A part that borrows the runtime image built into the compiler is releasable (`add_releasable_part` in `src/lib/executable.zig`): every reader of it, `write_executable`, `read_range` and the Mach-O writer's `compute_uuid` and code signature, takes it through `part_bytes`, 64 KiB to 256 KiB at a time, into a buffer of its own. On Linux and Windows `part_bytes` copies the bytes in place and then `release_read_bytes` tells the system the whole pages it has read may be dropped from memory, with `madvise(MADV_DONTNEED)` on Linux and `VirtualUnlock` on Windows. macOS keeps every page of the image that is read in place counted in the process's resident size, whatever `madvise` or `msync` is told, so there `copy_built_in` reads the bytes through `mach_vm_read`, which copies the pages into a new region without mapping them where the image lies, and gives the region back with `vm_deallocate`; `mach_vm_read` copies reads of two pages or fewer through the process's own mapping, which is why no reader takes less than 64 KiB. The pages are read-only pages of the compiler's own file, so the system reads one again from the file if it is needed again, and no byte changes; without the release, every compile would hold the whole runtime image, about 14 MB for x86_64, in memory once the linker had copied it. Only whole pages inside the part are released, since a page at either end may hold other data. The release is advice: where a system declines it, the compile goes on and holds more memory. `write_executable` streams the parts to the file, 8 MiB at most per write, because one write of a 100 MiB file takes about 0.66 s on the Windows runner and the same bytes in 8 MiB writes take about 0.03 s.

## Starting the program

```mermaid
sequenceDiagram
    participant OS as Kernel or loader
    participant Stub as Startup stub
    participant RT as jsn_runtime_start
    OS->>Stub: jump to the entry point
    Note over Stub: Windows only: copy each DLL's import address table into one table
    Stub->>RT: call (os, imports, runtime base, ProgramInfo, arguments, environment)
    Note over RT: set up the platform, apply the macOS slide, create the runtime
    RT->>RT: link and evaluate the modules, run the event loop
    RT->>OS: exit with the status
```

The three systems start a program differently. Linux jumps to the entry with the stack aligned and no return address, the argument count at the top of the stack, then the argument pointers, a zero pointer, the environment pointers and a zero pointer. macOS's dyld calls it like a C `main` function, with the argument count, the argument table and the environment table in the first three registers. Windows calls it with the Win64 convention and gives the command line and environment through library calls instead. The stub in `startup-stub.zig` hides all of that:

1. On x86-64 Linux, `mov r8, rsp` keeps the initial stack address as the fifth argument before anything moves the stack pointer, and `xor ebp, ebp` marks the outermost frame for debuggers. On aarch64 Linux, x29 and x30 are zeroed for the same reason and `add x4, sp, #0` keeps the initial stack address. The sixth argument is zero on Linux, because the environment table's address follows from the stack address and the argument count.
2. On x86-64 it aligns the stack to 16 bytes with `and rsp, -16`. aarch64 needs no alignment, because the stack is always 16-byte aligned there.
3. On macOS it moves dyld's argument table and environment table to the fifth and sixth argument registers (`mov r8, rsi` and `mov r9, rdx` on x86-64, `mov x4, x1` and `mov x5, x2` on aarch64) before it overwrites the registers dyld used. On Windows it puts zero in the fifth and sixth argument registers.
4. On Windows, each DLL's import address table ends with a zero entry, so the stub copies the tables one after another, with `rep movsq`, into one table in the data segment that the runtime can index.
5. It puts six arguments in registers with the runtime image's C convention (System V on x86-64, AAPCS64 on aarch64): the operating system number, the address of the imports table (0 on Linux), the address of the runtime image's first byte, the address of ProgramInfo, and the argument and environment addresses above.
6. It calls `jsn_runtime_start`, followed by `ud2` on x86-64 or `brk #0` on aarch64 in case it ever returns.

The addresses are fixups that the linker patches like any other relocation.

`jsn_runtime_start` in `runtime.zig`:

1. Fills the `Platform` record with the operating system, the imports table and the argument and environment table addresses, deriving the two tables from the initial stack on Linux. On Windows it fetches the standard input, output and error handles once, and the argument and environment addresses stay zero because the platform reads the command line and environment through its imports when they are asked for. Then it ignores SIGPIPE and SIGXFSZ on Linux and macOS, as node's `PlatformInit` does, so a write to a pipe nothing reads fails with `EPIPE` instead of ending the program.
2. Calls `apply_relocations` from `program-info.zig`. The slide is the placed runtime base minus the base the linker linked it at. On Linux and Windows the executable loads where it was linked, so the slide is 0 and nothing happens. On macOS the executable is position independent and may load anywhere, so the linker wrote a relocation table in the data segment that lists every slot holding an absolute address, the runtime image's relocated slots and the program's own, and this step adds the slide to each one.
3. Creates the runtime with `@frameAddress()` as the base of the main stack, which [stack-limits.md](stack-limits.md) measures the stack's depth from.
4. Links and evaluates the module graph, runs the event loop and exits with its status: 0, 1 after an uncaught exception or unhandled rejection, or 13 when the entry module's top-level await never settled.

## Linux: ELF

`elf-header.zig` writes the file header, one `PT_LOAD` program header per segment and a `PT_GNU_STACK` header that keeps the stack from being executable. The file is a static executable that is not position independent, so the kernel maps it at `0x400000`, where Linux linkers put such executables, and there is no dynamic linker, no imports and no relocation at load time.

On aarch64 the segments are laid out on 64 KiB pages, the largest page size aarch64 Linux uses, so the same file loads whatever page size the kernel was built with.

The runtime reaches Linux with raw system calls only, because the executable links no C library: `syscall` on x86-64 and `svc #0` on aarch64, in `platform-linux.zig`. The calls it makes include `read`, `write`, `mmap`, `munmap`, `mprotect`, `exit_group`, `clock_gettime`, `nanosleep`, `getrandom`, `getcwd`, `getpid`, `readlinkat`, `getppid`, the user and group id calls, `chdir`, `umask`, `kill`, `getrusage`, `ioctl` and `rt_sigaction`, with each processor's numbers from the kernel's tables. The signal handler `rt_sigaction` installs needs a restorer on x86-64, a few instructions that make the `rt_sigreturn` call; on aarch64 the kernel supplies its own.

Linux has no call for the machine's time zone. The runtime reads `TZ` and `/etc/localtime` itself, as [intl.md](intl.md#the-machines-time-zone) explains.

## macOS: Mach-O and the code signature

`macho-file.zig` writes the Mach-O header and load commands, and the `__LINKEDIT` data after the segments. The segments are:

- `__PAGEZERO`: the low 4 GiB, unmapped, so a null or truncated pointer faults.
- `__TEXT`: from the start of the file, with a `__text` section from the end of the headers to the end of the runtime's code.
- The linker's writable segments. The last one holds the `__got` at its start, one 8-byte entry per import.
- `__LINKEDIT`: the bind opcodes, the symbol table, the indirect symbol table, the string table and the code signature.

The header sets `MH_PIE`, so the kernel loads the program at a random address, which is why the runtime applies the slide. The other load commands are `LC_DYLD_INFO_ONLY`, `LC_SYMTAB`, `LC_DYSYMTAB`, `LC_LOAD_DYLINKER` (`/usr/lib/dyld`), `LC_MAIN` (with the stub as the entry), `LC_BUILD_VERSION` (macOS 11.0 as both minimum and SDK, the first version that runs on Apple silicon), `LC_UUID`, `LC_LOAD_DYLIB` (`/usr/lib/libSystem.B.dylib`) and `LC_CODE_SIGNATURE`.

dyld fills the `__got` by running the bind opcodes. Every import is weak, so dyld starts the program even on a macOS whose libSystem lacks one of the functions; that entry is then 0. The runtime asserts that an entry is not 0 when it calls it.

The UUID is two 64-bit XxHash3 hashes of the file's parts, with seeds 0 and 1, and the RFC 4122 version and variant bits set. The same program always gets the same UUID.

### The code signature

macOS on Apple silicon runs only signed code, so every macOS executable ends with an ad-hoc signature, which needs no certificate. `macho-code-signature.zig` writes it as Apple's `ld` and Zig's linker do for a program with no entitlements: a SuperBlob holding one CodeDirectory, flagged `CS_ADHOC | CS_LINKER_SIGNED`, which lists the SHA-256 hash of every 4 KiB page of the file before the signature. Every field is big-endian.

- The page size is 4 KiB on both processors, as `codesign` uses, even though aarch64 macOS has 16 KiB memory pages.
- The identifier is always `jsn-executable`, because the compiler writes the bytes before it knows the output file name, and a fixed name keeps an executable's bytes the same wherever it is written.
- The CodeDirectory names `__TEXT` as the executable segment of the main program.
- The signature hashes every byte before it, so it is written last. Hashing is most of the time a macOS compile takes on a processor without SHA-256 instructions, so the pages are split across up to 8 tasks, each at least 1 MiB of pages. A file smaller than two such runs is hashed on the calling thread.

Anything that changes the file after the signature is written makes macOS refuse to run it.

#### What the signature leaves out

The signature is the least macOS needs to run the file on the machine that compiled it, and nothing more:

- **No entitlements.** The CodeDirectory has no special slots (`nSpecialSlots` is 0) and the SuperBlob holds no other blob, so jsn can't embed an entitlements plist. Zig's linker can, with `-entitlements`, as a second blob whose hash goes in one of the CodeDirectory's special slots, and jsn has no option for it.
- **No requirements blob.** The SuperBlob holds the CodeDirectory alone, with no designated requirements, as Apple's `ld` writes for an ad-hoc signature.
- **No certificate.** The signature is ad-hoc only: no CMS signature blob, no Developer ID certificate and no team identifier (`teamOffset` is 0).
- **No hardened runtime.** The flags are `CS_ADHOC | CS_LINKER_SIGNED` alone, without `CS_RUNTIME`.
- **No notarization.** Apple notarizes only files signed with a Developer ID certificate and the hardened runtime, so a jsn executable can't be notarized as it comes out of the compiler.

An executable compiled and run on the same Mac runs as it is. One that is downloaded gets the quarantine attribute, and Gatekeeper may refuse to open it. To ship one, sign it again with Apple's tools after jsn writes it: `codesign --force --sign` with a Developer ID Application certificate and `--options runtime`, adding `--entitlements` with a plist if the program needs one, then submit it with `xcrun notarytool`. With `--force`, `codesign` replaces the ad-hoc signature jsn wrote.

### The platform layer on macOS

macOS has no stable system call interface, so the runtime calls libSystem functions through the `__got`, whose address the stub passes as the imports table. `platform-macos.zig` calls them with the C convention. The table, in order:

`write`, `mmap`, `munmap`, `mprotect`, `exit`, `clock_gettime`, `nanosleep`, `getentropy`, `sysconf`, `getcwd`, `getpid`, and the functions the `os` and `process` support added, ending with `read`, `getppid`, the user and group id functions, `chdir`, `umask`, `kill`, `getrusage`, `isatty`, `setenv`, `unsetenv`, `_NSGetExecutablePath`, `_NSGetEnviron`, `realpath` and `sigaction`. The full list in order is `macos_imports` in `platform.zig`, mirrored in `os-imports.zig`.

`mprotect` makes the guard pages below each coroutine's stack. The machine's time zone comes from `TZ` and `/etc/localtime`, as on Linux. The live environment is read through `_NSGetEnviron` each time, because `setenv` can move the environment table dyld passed.

## Windows: PE

`pe-file.zig` writes the DOS header, the PE signature, the COFF file header, the PE32+ optional header and one section header per segment, all in the first 512 bytes. Each segment becomes a section, and the first one starts one 4 KiB page after the base. The sections follow each other in memory with no gaps, as the Windows loader needs. In the file, sections are aligned to 512 bytes, the smallest the format allows.

- The image loads at `0x140000000`, above 4 GiB so a truncated 32-bit pointer faults. It has no base relocations and `DYNAMIC_BASE` is off, so it loads there or not at all, and the absolute addresses the linker wrote hold.
- `NX_COMPAT` and `LARGE_ADDRESS_AWARE` are set, and the subsystem is the console (`WINDOWS_CUI`), version 6.0.
- The file is unsigned. Of the data directories only the import directory and the import address table are filled, so the certificate table that would hold an Authenticode signature is empty, and the optional header's checksum is 0. Windows runs unsigned console programs, but SmartScreen may warn before it opens one that was downloaded. To ship one, sign it after jsn writes it with Microsoft's `signtool sign` and a code-signing certificate.
- The loader reserves 16 MiB for the main thread's stack. The stack budget in `stack-limit.zig` stays 7 MiB, so a program recurses as deep on Windows as on Linux and macOS, and the reserve past the budget covers the loader frames and the runtime's larger Windows frames while it builds and throws an error. Only one page is committed at first, and the guard page below it grows the stack as it is touched, which is why both the compiled code and the x86-64 runtime image probe each page of a large frame in order.

The import data sits at the start of the data segment: the import directory, one import lookup table and one import address table per library, the hint/name entries and the library names. Each hint is 0, so the loader looks every name up in the library's export table. The loader overwrites each address table entry with the function's address, and the startup stub copies the address tables into one contiguous table after the import data.

### The platform layer on Windows

`platform-windows.zig` calls the functions with the Microsoft x64 convention. The table, in order:

- From kernel32.dll: `GetStdHandle`, `WriteFile`, `VirtualAlloc`, `VirtualFree`, `VirtualProtect`, `ExitProcess`, `QueryPerformanceCounter`, `QueryPerformanceFrequency`, `GetSystemTimePreciseAsFileTime`, `Sleep`, `GetDynamicTimeZoneInformation`, `GetUserGeoID`, `GetCurrentDirectoryW`, `GetCurrentProcessId`, and in the second kernel32 run the functions the `os` and `process` support added, ending with `GetCommandLineW`, `GetEnvironmentStringsW`, `FreeEnvironmentStringsW`, `GetModuleFileNameW`, `SetEnvironmentVariableW`, `SetCurrentDirectoryW`, `TerminateProcess`, `GetProcessTimes`, `K32GetProcessMemoryInfo`, `ReadFile`, `GetConsoleMode`, `SetConsoleCtrlHandler` and `GetExitCodeProcess`.
- From bcryptprimitives.dll: `ProcessPrng`, the random source Windows 10 and later document for user-mode programs.
- From advapi32.dll, ntdll.dll and iphlpapi.dll: the user name, registry, version, system information, process information and adapter functions. The full list in order is `windows_imports` in `platform.zig`, mirrored in `os-imports.zig`.

`VirtualProtect` makes the guard pages below each coroutine's stack. `GetDynamicTimeZoneInformation` names the machine's time zone, and the registry functions of advapi32.dll find the name when it is missing, as [intl.md](intl.md#the-machines-time-zone) explains.

## The platform interface

`platform.zig` is the runtime's only way to the operating system. Everything else in `src/runtime` calls these functions, which switch on the operating system the stub passed:

| Function | Used for |
| --- | --- |
| `write_bytes` | standard output and standard error, in one call |
| `map_pages`, `unmap_pages` | the heap's chunks and large cells, coroutine stacks |
| `protect_pages_none` | coroutine stack guard pages |
| `exit_process` | ending the process with a status |
| `monotonic_nanoseconds` | `performance.now` and timers |
| `wall_clock_nanoseconds` | `Date.now` |
| `sleep_nanoseconds` | the event loop waiting for its next timer |
| `fill_random` | seeding `Math.random` and symbols' hash codes |
| `machine_time_zone`, `user_region` | the machine's time zone and the user's nation on Windows, for local time |
| `current_directory` | the current directory, for `path.resolve` in the built-in Node.js modules |
| `argument_count`, `argument_at` | the program's arguments, for `process.argv` |
| `environment_count`, `environment_at`, `environment_each`, `environment_variable`, `set_environment` | the environment, for `process.env` |
| `executable_path`, `parent_process_id`, `process_ids`, `set_user_id`, `set_group_id` | `process.execPath`, `process.ppid` and the id functions |
| `change_directory`, `file_mode_mask`, `kill_process` | `process.chdir`, `process.umask` and `process.kill` |
| `cpu_usage`, `resource_usage` | `process.cpuUsage` and `process.resourceUsage` |
| `start_waiting_read`, `wait_for_reads`, `stream_is_tty` | `process.stdin`, a terminal's `ReadStream` and the streams' `isTTY` |
| `install_signal_handler`, `take_pending_signals` | signal events such as `process.on('SIGINT')` |

Every mapping is a multiple of 64 KiB and aligned to it, because Windows reserves address space in 64 KiB granules and 64 KiB is a multiple of every page size Linux and macOS use.

### Arguments, environment, process operations and signals

The `Platform` record holds the argument and environment table addresses the startup stub passed, on Linux and macOS. `argument_count` and `argument_at` read the argument table there; on Windows they parse the command line `GetCommandLineW` returns with the rules `CommandLineToArgvW` uses, which `platform-windows.zig` implements and its tests check: quotes group, backslashes are literal except before a quote, and the first argument in quotes ends at its closing quote. Arguments and environment entries come out as WTF-8 in a buffer the caller gives, and an entry that does not fit is refused rather than cut short.

The environment is read live. On macOS `_NSGetEnviron` gives the current table and `setenv` and `unsetenv` change it. On Windows `GetEnvironmentStringsW` gives the current block, whose entries that start with `=` hold each drive's current directory and are skipped, and `SetEnvironmentVariableW` changes it. On Linux there is no C library `environ` to change and the starting table's strings have no room to grow, so `platform-linux.zig` keeps an overlay: the names the program set or removed, in a fixed table of 512 entries with their names and values in mapped memory that grows by doubling. `environment_variable`, `environment_count`, `environment_at` and `environment_each` read the overlay over the starting table, or over `/proc/self/environ` in a test platform with no table. A replaced variable keeps its starting position, an added one follows the starting entries, a removed one is hidden, and a duplicate starting entry is hidden behind the first of its name. The overlay lives in globals in `platform-linux.zig` because the `Platform` record is copied by value and the API takes it as const, so the state cannot live in the record; a child process started by other means would not see the overlay's changes. Setting a 513th distinct name fails. Linux's `environment_at` finds an index by walking the entries before it, each checked against the ones before that for a duplicate name, so reading every entry by its index takes time growing with the cube of the variables, which made `{ ...process.env }` take a second on a debug runtime with 200 variables. Code that reads them all, `process.env`'s `ownKeys` trap and a child process's default environment, calls `environment_each`, which visits them in one pass; macOS and Windows go through `environment_at` there, which costs little.

The process operations follow each system. The executable path is the `/proc/self/exe` link on Linux, with the kernel's ` (deleted)` suffix dropped, `_NSGetExecutablePath` resolved with `realpath` on macOS, and `GetModuleFileNameW` on Windows. The parent id is `getppid` on Linux and macOS and the `InheritedFromUniqueProcessId` field of `NtQueryInformationProcess` on Windows. User and group ids are read and set on Linux and macOS only; `process_ids` returns null on Windows and setting an id there returns ENOSYS. `file_mode_mask` is `umask` on Linux and macOS; Windows has no such mask, so the platform keeps the value itself, starting at `0o022`, and returns the previous kept value, and no file creation reads it there. `kill_process` is `kill` on Linux and macOS, signal zero included. On Windows signal zero checks the process is still running through `OpenProcess` and `GetExitCodeProcess`, SIGKILL and SIGTERM end it with `TerminateProcess` and exit code 1, and any other signal is refused, because Windows has no way to deliver it. Error numbers are errnos on Linux and macOS and Windows error codes on Windows. `resource_usage` is `getrusage` on Linux and macOS, with the maximum resident set size converted from bytes to kilobytes on macOS, and `GetProcessTimes` with `K32GetProcessMemoryInfo` on Windows, where only the times, the peak working set and the page fault count are reported and the other fields are zero. `read_standard_input` is a blocking read of file descriptor 0 on Linux and macOS and `ReadFile` on the standard input handle on Windows, where a closed pipe is the end of the input. `stream_is_tty` is a `TCGETS` ioctl on Linux, `isatty` on macOS and `GetConsoleMode` on Windows.

Signals are recorded, never delivered inside a callback. `install_signal_handler` installs a handler whose whole work is setting the signal's bit in an atomic mask in `platform.zig`: `rt_sigaction` on Linux, `sigaction` on macOS, both with SA_RESTART so an interrupted system call is restarted, and `SetConsoleCtrlHandler` on Windows, where only SIGINT and SIGBREAK can be heard, from the console's Ctrl+C and Ctrl+Break. The mask is a global because a handler runs between any two instructions with no `Runtime` to reach, and on Windows it runs on a thread the system makes. The event loop takes the mask in its drain, after the tick queue and jobs of a turn, and calls the runtime's `signal_hook` once per signal with the signal number; the process global sets the hook and keeps `signal_listeners` up to date, and the loop stays alive while listeners exist. Its wait is capped at 10 milliseconds while listeners exist, because the handler does not wake the sleep on Windows, so a signal is delivered promptly even when the next timer is far off. Two arrivals of one signal before the loop takes the mask are delivered once, and a signal that arrives before the hook is set stays pending until it is.

## Adding to the platform

To give the runtime a new operating system function:

1. Add it to `platform.zig`, with a case for each operating system.
2. On Linux, add the system call number for both processors to `platform-linux.zig`.
3. On macOS or Windows, add the function to the end of the table in `platform.zig` (`macos_imports` and `macos_index`, or `windows_imports` and `windows_index`) and to the same place in `os-imports.zig`'s list. The two lists must match entry for entry. The comment in `os-imports.zig` says `main.test.zig` checks this, but no test does today, so compare them by hand. On Windows, a function from a new library starts a new run in the table, which adds an import directory entry and a copy in the startup stub.

The format writers size their tables from `os-imports.zig`, so they need no change.

## Tests

- `elf-header.test.zig`, `macho-file.test.zig`, `macho-code-signature.test.zig` and `pe-file.test.zig` check the headers each writer produces.
- `startup-stub.test.zig` checks the stub's bytes and fixups for each target.
- `runtime-image.test.zig` builds small ELF files in memory and checks the segments, symbols and relocations read from them, and that files the linker cannot place are refused.
- `executable.test.zig` checks the parts, the gaps and streaming.
- `linker.test.zig` links programs and checks the layout and patching.
- The smoke tests in CI compile programs for each target and run them on a machine of that target, which is the real test that each format loads and starts.
