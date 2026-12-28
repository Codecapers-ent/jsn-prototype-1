# Call sites: V8's stack trace API

node gives programs V8's stack trace API: when `Error.prepareStackTrace` is a function, the first read of an error's `stack` calls it with the error and an array of CallSite objects, one for each frame that was running when the error was made or `Error.captureStackTrace` was called, and the stack is whatever it returns. Packages read their callers' files and lines this way. Express 5 needs it: depd, which Express, its router and http-errors load as they start, calls `Error.captureStackTrace` with `Error.prepareStackTrace` set to read the file of the module that loaded it.

jsn gives the same API for the frames of compiled JavaScript code. This page says how.

## What a program sees

- `Error.prepareStackTrace(error, callSites)` is called on the first read of `stack`, with `this` the `Error` constructor, as node's `maybeOverridePrepareStackTrace` calls it: `globalThis.Error.prepareStackTrace` first, then the intrinsic `Error`'s. When neither is a function, the stack is jsn's usual text.
- The call sites are captured when the error is made, or when `Error.captureStackTrace(target, fn)` runs, which leaves out the frames above the topmost call of `fn`, and no frames at all when `fn` is not on the stack. `Error.stackTraceLimit` caps how many there are, as in V8.
- Each CallSite has V8's methods: `getThis`, `getTypeName`, `getFunction`, `getFunctionName`, `getMethodName`, `getFileName`, `getLineNumber`, `getColumnNumber`, `getEvalOrigin`, `getScriptNameOrSourceURL`, `isToplevel`, `isEval`, `isNative`, `isConstructor`, `isAsync`, `isPromiseAll`, `getPromiseIndex` and `toString`. `getThis` and `getFunction` give undefined for strict mode code. A file name is the absolute path of a CommonJS module and the `file:` URL of an ES module. The line and column are those of the call the frame was making, the property's name for a call of a member such as `a.b()`, as V8 gives them.

## Not finished

These are unfinished, for the planned call stacks feature, not accepted differences from node:

- Frames of built-in functions, such as `Array.prototype.map` calling a callback, and of node's own JavaScript, such as `Module._compile`, are missing: only compiled frames are on the list.
- An async function's callers are missing once it has awaited, as its code then runs on its own coroutine, whose chain of frames ends there.
- Calls that the runtime makes for an operator or a property read, such as a getter, report the place of the call that encloses them.
- The text of `stack` without `Error.prepareStackTrace` still has one `at <anonymous>` line rather than a line for each frame.

## How it works

```mermaid
flowchart LR
  L[lowering: source_position before each call] --> B[backends note the code offset]
  B --> K[linker: tables of functions and positions]
  K --> R[runtime: walk frame pointers, look up each return address]
  R --> C[CallSite objects]
```

1. **Lowering** (`src/lib/lower-expressions.zig`, `call_position`): `lower_expression` sets `FunctionLowering.position` for each call, `new` and tagged template, and `lower_context.call` emits a `source_position` IR instruction (`src/lib/ir.zig`) before a runtime call that can run JavaScript when the place has changed. In a CommonJS module, the module wrapper's text on line 1 (`commonjs.zig`) is not counted, as node compiles the module's text alone. Each function's FunctionInfo blob is recorded in `ir.Function.info`.
2. **Backends** (`src/lib/x86-64-backend.zig`, `src/lib/aarch64-backend.zig`): `append_function` notes the code offset of each `source_position` in `CodeBuffers.positions` and emits no code.
3. **Linker** (`src/lib/linker.zig`, `__write_program_call_sites`): writes two tables at the end of its read-only data, and their offsets and counts into the last four words of the ProgramInfo record (`src/runtime/program-info.zig`): every function with a FunctionInfo record (code offset, code size, frame size, FunctionInfo offset), then every call position (code offset, line, column), both in the order of the code. Offsets count from the ProgramInfo record, so they need no relocation. `wants_call_sites` writes them only when the program names `prepareStackTrace` or names properties by keys worked out as it runs.
4. **Runtime** (`src/runtime/builtins/call-sites.zig`): `capture_body` walks the chain of frame pointers from its own frame. Compiled code keeps the chain (`push rbp; mov rbp, rsp` and `stp x29, x30`), and the runtime is built with frame pointers (`build.zig`, `.omit_frame_pointer = false`) so the chain runs through runtime frames to the compiled frames below. Each return address is looked up in the table of functions; for a compiled frame, the callee, `this` and new.target are read from its parameter slots (`fp - frame_size + 8 * slot`), and the last call position before the return address gives the line and column. The walk stops at a zero frame pointer, as a coroutine's first frame has (`coroutine.zig`), and at any word that cannot be the next frame on the stack. The CallSites go into a WeakMap on the runtime (`rt.error_call_sites`), and each CallSite's data into another (`rt.call_site_data`), so a program cannot see them.
5. **errors.zig**: `install_stack_skipping` runs the capture and the `stack` getters in `builtins/error.zig` run `prepared_stack` first. Both reach the code through slots named `prepareStackTrace` (`define.member`), so an executable holds the call-site code only when the program names `prepareStackTrace` (docs/tree-shaking.md). The CallSite methods are members too, kept by name.

## Changing it

- A new kind of call in lowering that runs JavaScript code goes through `lower_context.call`, which marks it; give its node a place in `call_position` if V8 reports one of its own.
- The frame layout is shared: `frame_at` reads slots 1, 2 and 5 (`ir.parameter_slots`), so a change to the parameter slots or the frame layout of either backend changes it.
- The ProgramInfo record is ten words, `linker.program_info_size`; the module records follow it.
- Tests: `examples/language/exceptions/call-sites.js` and `call-sites-commonjs/main.js` compare the call sites with node's, and `scripts/test-express.sh` runs an Express 5 app.
