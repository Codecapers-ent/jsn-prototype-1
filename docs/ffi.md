# node:ffi and native libraries

`node:ffi` lets a program load a native shared library and call its functions. Node.js v26.15.0 implements it in `lib/ffi.js`, `lib/internal/ffi-shared-buffer.js`, `lib/internal/ffi/fast-api.js` and the C++ binding in `src/node_ffi.cc` and `src/ffi/`, over libffi and V8's Fast API.

jsn compiles every program ahead of time and never writes machine code at run time (see `CLAUDE.md`), so it cannot use libffi's closures or emit node's Fast API trampolines. This page explains the native layers jsn has for `node:ffi`, how each works and where the code is. **The `node:ffi` module itself is not in yet**: these layers are its groundwork, and the last section says what is left.

```mermaid
flowchart LR
    program["Program code"] --> module["node:ffi module (not yet written)"]
    module --> loader["platform-library.zig: dlopen, LoadLibraryExW"]
    module --> abi["ffi-abi.zig: call invoker, callback thunks"]
    module --> order["ffi-hash-order.zig: listing order"]
    loader --> os["The system's own loader maps the library"]
    abi --> native["Native function"]
    native -->|calls a callback pointer| thunk["Precompiled thunk"] --> abi
```

## Calling native functions: `src/runtime/ffi-abi.zig`

A call goes through one assembly routine per calling convention, written in global assembly in `ffi-abi.zig` and compiled into the runtime library like any other code:

- `jsn_ffi_invoke_sysv`: x86_64 Linux and macOS.
- `jsn_ffi_invoke_win64`: x86_64 Windows, with its 32 bytes of shadow space and positional registers.
- `jsn_ffi_invoke_aarch64`: aarch64 Linux (AAPCS64) and macOS (Apple arm64, which packs stack arguments at their natural alignment; `CallBuilder` places them).

`CallBuilder` takes the arguments one at a time, as libffi's `ffi_call` does from a `ffi_cif`, and fills a `CallFrame`: the target, eight integer and eight vector register values, the stack words and the count of vector registers used (x86_64 System V passes it in `al` for variadic callees). The routine loads the registers, copies the stack words, calls the target and stores both return registers. `read_return` and `extend` give integer results extended from their own width, as libffi's `ffi_arg` holds them.

`Type` lists the types a signature can name, one for each libffi `ffi_type` node uses (`void`, the 8, 16, 32 and 64-bit integers, `float`, `double`, `pointer`). `default_abi` picks the convention from the operating system the runtime finds at startup, and `char_is_signed` gives C's `char` signedness, which decides what node's `char` type maps to: unsigned on aarch64 Linux only.

The runtime itself is called with System V on x86_64 on every system (as `coroutine.zig`'s `switch_call` is), so the Win64 invoker is the one place that switches convention for a call out.

## Callbacks: precompiled thunks

node's `registerCallback` asks libffi for a closure, which needs memory that is both written and executed. jsn has instead a fixed pool of `thunk_count` (1024) thunks, generated at compile time as global assembly: each loads its own slot number and jumps to `jsn_ffi_callback_entry`. The entry saves the argument registers of the convention in use (`jsn_ffi_windows`, set by `set_callback_abi`, picks System V or Win64 on x86_64; the Win64 half also keeps `rsi`, `rdi` and `xmm6` to `xmm15`, which Win64 callees must preserve), then calls `jsn_ffi_callback_dispatch` with the slot, the saved registers, the caller's stack arguments and a return area. The dispatcher hands these to `callback_handler`, which the `node:ffi` module will set; `CallbackArguments.next` reads each argument as the convention placed it and `set_callback_return` fills the return registers. With no handler a callback returns zero.

`thunk_address` and `thunk_slot` turn a slot into the address native code is given and back, which is what `unregisterCallback` will look up. Because the pool is fixed, a program can have at most 1024 callbacks registered at once; node has no such limit.

## Loading libraries: `src/runtime/platform-library.zig`

`open_library`, `library_symbol` and `close_library` do what libuv's `uv_dlopen`, `uv_dlsym` and `uv_dlclose` do for node, and `Message` holds the text `uv_dlerror` would give, which node puts after `dlopen failed: ` and `dlsym failed: `:

- Linux and macOS: `dlopen` with `RTLD_LAZY`, `dlsym` and `dlclose`, reading `dlerror` as libuv does (a symbol whose address is 0 with no error is found).
- Windows: `LoadLibraryExW` with `LOAD_WITH_ALTERED_SEARCH_PATH`, `GetProcAddress` and `FreeLibrary`. The error text is `FormatMessageA`'s, in US English and then the system language, with the file name put in for `ERROR_BAD_EXE_FORMAT`, as libuv's `uv__dlerror` builds it.

`current_thread_id` gives the thread id (`gettid`, `pthread_threadid_np`, `GetCurrentThreadId`) node compares before running a callback, since a callback may only run on the thread that registered it.

The system's loader maps the library's code. The runtime never makes memory executable itself, so `CLAUDE.md`'s rule against run-time code holds.

## Dynamically linked Linux executables

A jsn Linux executable is static and has no loader, so it cannot open a library. When a program imports `node:ffi`, `linker.uses_native_libraries` says so and the linker writes a dynamically linked executable instead:

- `elf-header.zig`'s `write_dynamic_headers` adds `PT_PHDR`, `PT_INTERP` (`/lib64/ld-linux-x86-64.so.2` or `/lib/ld-linux-aarch64.so.1`) and `PT_DYNAMIC` to the program headers.
- `elf-dynamic.zig` writes the read-only tables after the headers (the interpreter path, `.dynsym`, `.dynstr`, a one-bucket SysV hash table and `R_X86_64_GLOB_DAT` or `R_AARCH64_GLOB_DAT` relocations) and, at the start of the data segment, the imports table and the dynamic section: `DT_NEEDED` `libc.so.6` and `libdl.so.2`, `DF_BIND_NOW` and `DF_1_NOW`.
- The system's dynamic loader fills the imports table with `dlopen`, `dlsym`, `dlclose` and `dlerror` (`platform.linux_imports` lists them, `os_imports.linux_imports` gives the linker the same list) before jumping to jsn's entry, and the startup stub (`encode_stub_dynamic`) passes the table's address to the runtime, where it passes nothing for a static executable.

Every other program stays static, with no `PT_INTERP`. A dynamically linked executable needs the GNU C library on the machine it runs on.

## The listing order: `src/runtime/builtins/ffi-hash-order.zig`

node keeps a library's symbols and functions in `std::unordered_map<std::string, ...>` and lists them by walking it, so `lib.symbols` and `lib.functions` come out in libstdc++'s hash-table order. `OrderedMap` reproduces it: `hash_bytes` is libstdc++'s `std::hash<std::string>`, buckets follow `_Prime_rehash_policy` (13 buckets at the first insertion, then 29, 59, 127 and on), a new node goes at the start of its bucket, a rehash keeps libstdc++'s relinking order and `clear` keeps the bucket count. The tests compare it with a g++ build of the same map. node's macOS and Windows builds use libc++ and Microsoft's library, which iterate in other orders; jsn will list in libstdc++'s order on every system.

## What is left

The module itself, `src/runtime/builtins/node-ffi.zig`, registered in `src/lib/node-modules.zig` and dispatched from `builtins/node-modules.zig`, translating node's sources:

- `DynamicLibrary` (the `lib/ffi.js` wrapper over the native class), `dlopen`, `dlclose`, `dlsym`, the `export*` functions, `suffix` and `types`.
- The binding's memory helpers (`get*`, `set*`, `toString`, `toBuffer`, `toArrayBuffer`, `exportBytes`, `getRawPointer`), `getCurrentEventLoop` and the callback functions, with node's argument checks and messages.
- Which of node's three call paths a signature takes (Fast API, shared buffer or generic, by `IsFastCallEligible` for the processor and system) decides whether the program gets a JavaScript wrapper and which errors it sees, so the module reproduces that choice and each wrapper's checks, then always makes the call through `ffi-abi.zig`.
- An object class for libraries with a finalizer that closes a collected library, `ERR_FFI_LIBRARY_CLOSED` (already in `internal/errors`' `codes`), node's `ExperimentalWarning` once, and `process.dlopen` through Node-API, which needs the executable to export the `napi_*` functions.

### Notes for whoever writes the module

What node v26.15.0 was seen to do on x86_64 Linux, which the module has to match:

- A function whose signature takes the Fast API path and needs no JavaScript wrapper (such as `sqrt(f64)`, or zero-argument `getpid()`) is the native function itself: own keys `length`, `name`, `pointer`; `length` is the argument count; `pointer` is a writable, enumerable, configurable BigInt; no `prototype`; `new f()` throws "f is not a constructor". Signatures with integer, pointer, string or buffer arguments get `fast-api.js`'s wrapper, and those that fail `IsFastCallEligible` (more than 8 arguments, a `function` type, past the register limits) get `ffi-shared-buffer.js`'s wrapper; both copy `name`, `length` and `pointer`. `toFunction` always gives the generic native function, named `<pointer>`, with `length` 0. On Windows every Fast API signature needs the wrapper, because node has no library guard there.
- The wrappers' errors are `TypeError`s with `code` `ERR_INVALID_ARG_VALUE` and the C++ messages ("Argument 0 must be an int32", "Invalid argument count: expected 1, got 2"). A closed library gives the Node.js-style `Error [ERR_FFI_LIBRARY_CLOSED]: Library is closed` from a Fast API wrapper but the C++ plain `Error` "Library is closed" (with `code`) from every other path. The shared-buffer wrapper checks the arguments before it finds the library closed.
- `DynamicLibrary` is an ordinary function (length 1, writable non-enumerable `prototype`); called without `new` it throws `TypeError` "Class constructor DynamicLibrary cannot be invoked without 'new'" with code `ERR_CONSTRUCT_CALL_REQUIRED`. Each instance has own accessors `path` and `symbols` (getters named `""`, shared by every instance, enumerable, not configurable). The prototype's keys, in order: `functions` (getter named `get`), `close`, `getFunction` (2), `toFunction` (2), `getFunctions` (1), `getSymbol`, `getSymbols`, `registerCallback`, `unregisterCallback`, `refCallback`, `unrefCallback` (each 0, enumerable), `constructor` (not enumerable), `[Symbol.dispose]` (the same function as `close`, enumerable). A method called on anything else throws `TypeError` "Illegal invocation". `new DynamicLibrary(null).path` is `""`.
- A callback runs synchronously inside the native call and drains no microtasks or ticks. A callback that throws prints "Callbacks cannot throw an exception" and node's native and JavaScript stack traces, then aborts (exit status 134); jsn can print the message and abort as `process.abort` does.
- node emits "ExperimentalWarning: FFI is an experimental feature and might change at any time" once, when the module loads. `require('module').builtinModules` lists `node:ffi`, and `require('ffi')` without the scheme fails.
- A library's C code that writes with `printf` leaves output in the C library's buffer, which node flushes when it exits through libc's `exit`. jsn's Linux exit is a system call, so a dynamically linked executable should call the C library's `exit` (add it to `platform.linux_imports`) or that output is lost.
