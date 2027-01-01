# Stack limits

Unbounded recursion in a jsn program throws a `RangeError` with the message `Maximum call stack size exceeded`, which a `catch` block can handle, and the program carries on as it would in node. This doc explains how jsn catches it before the native stack runs out, for someone about to change it.

## In short

Compiled code never checks how deep the stack is. It calls every JavaScript function through the runtime, and the runtime compares the stack pointer with a limit before it runs a function's machine code. When the stack pointer is below the limit, it throws the `RangeError` instead of making the call. The limit leaves room below it for the work of throwing.

The runtime also counts how deeply it recurses on its own behalf, through getters, `toPrimitive`, `JSON` and `Array.prototype.flat`, and throws the same error past 4000 levels or past the stack limit.

## Where the code is

- `src/runtime/stack-limit.zig`: the limit, `check_stack` and the error.
- `src/runtime/function.zig`: `invoke_code`, which every call of compiled code goes through, calls `check_stack`.
- `src/runtime/object.zig`: `enter_native` and `leave_native`, the depth count for the runtime's own recursion.
- `src/runtime/runtime.zig`: `jsn_runtime_start` records the base of the main stack.
- `src/runtime/coroutine.zig`: coroutine stacks and their guard pages.
- `examples/language/error-propagation/stack-overflow.js`: the example and smoke test.

## The two kinds of stack

JavaScript code runs on one of two kinds of stack, and each has its own limit.

```mermaid
flowchart TB
    subgraph main["Main stack, 8 MiB"]
        direction TB
        base["stack_base: the frame of jsn_runtime_start"] --> budget["7 MiB that code may use"] --> mlimit["limit: stack_base - 7 MiB"] --> spare["about 1 MiB for the startup frames and the work of throwing"] --> osguard["the operating system's guard page"]
    end
    subgraph co["Coroutine stack, one mapping"]
        direction TB
        top["top of the stack"] --> usable["256 KiB stack, less the margin"] --> climit["limit: guard end + 64 KiB"] --> margin["64 KiB margin for the work of throwing"] --> guard["64 KiB guard, no access"]
    end
```

### The main stack

`jsn_runtime_start` passes its own frame address to `create_runtime`, which stores it as `rt.stack_base`, the highest stack address the program uses. The limit on the main stack is `stack_base` less a budget of 7 MiB on every operating system:

- Linux and macOS give the main thread an 8 MiB stack by default.
- Windows executables reserve 16 MiB for the main thread, because `pe-file.zig` sets that as the stack reserve. The budget stays 7 MiB, so a program recurses as deep on Windows as elsewhere, and the reserve past the budget covers the loader frames above `jsn_runtime_start` and the runtime's larger Windows frames, such as its wide path buffers, while it builds and throws an error. Only the pages a program touches are committed, so the larger reserve costs address space and no memory.

The 1 MiB left over on Linux and macOS, and the larger reserve past the budget on Windows, cover the frames above `jsn_runtime_start` and everything the runtime does to build and throw the error. If a machine gives the main thread less than about 8 MiB, for instance with a smaller `ulimit -s` on Linux, the stack runs out before the limit and the process ends the way any native program does when it runs out of stack.

If `stack_base` is smaller than the budget, the limit is 0 and the check never fires. That happens only in tests.

`stack_base` also tells the garbage collector where the main stack ends when it scans it, as [garbage-collection.md](garbage-collection.md#native-stacks) explains.

### Coroutine stacks

A generator, an async function, an async generator and a module body with top-level `await` run on a coroutine stack of their own. Each one is a single mapping of 320 KiB: a 64 KiB guard at the bottom, made inaccessible with `protect_pages_none`, and a 256 KiB stack above it. The guard is 64 KiB, not one page, because every mapping is made in 64 KiB units, as [executables.md](executables.md#the-platform-interface) explains.

While a coroutine runs, `rt.current_coroutine` points at its record, and the limit is the end of its guard plus a 64 KiB margin. So code on a coroutine can recurse through about 192 KiB before it throws. If something did reach the guard, the process would fault there instead of writing over other memory.

Finished coroutine stacks go to a pool of up to 16, so a program that makes many generators maps few stacks.

## The checks

### check_stack

```zig
pub inline fn check_stack(rt: *Runtime) Thrown!void {
    if (is_exhausted(rt, @frameAddress())) {
        return throw_stack_overflow(rt);
    }
}
```

It is inline, so `@frameAddress()` is the frame of the function that calls it. `is_exhausted` compares that address with `stack_limit_of(rt)`, which picks the coroutine's limit or the main stack's. `throw_stack_overflow` throws a `RangeError` with the message `Maximum call stack size exceeded`, the same as node's.

`invoke_code` calls it before it runs any function object's machine code. Compiled code calls other JavaScript functions only through the runtime (`jsn_call`, `jsn_construct`, `jsn_super_call` and the others), and they all reach `invoke_code`, as does a getter, a setter, a `toString` or a callback that a built-in calls. So every recursion through JavaScript functions passes the check, and the error is thrown in the caller, which then handles it like any other exception: its `catch` and `finally` blocks run.

### enter_native and leave_native

Some runtime code recurses through objects by itself, without calling a JavaScript function for each level. It brackets each level with `enter_native` and `leave_native`:

| Function | Recurses through |
| --- | --- |
| `to_primitive` in `conversions.zig` | `valueOf`, `toString` and `Symbol.toPrimitive` calls |
| `flatten_into` in `builtins/array.zig` | nested arrays in `flat` |
| `parse_value` in `builtins/json.zig` | nested arrays and objects in `JSON.parse` |
| `internalize` in `builtins/json.zig` | the reviver walk in `JSON.parse` |
| `serialize_property` in `builtins/json.zig` | nested values in `JSON.stringify` |

`enter_native` throws the same `RangeError` when `rt.native_depth` has reached 4000 or when `check_stack` fails, and otherwise raises the depth by one. `leave_native` lowers it. The count keeps this recursion well inside the stack even when each level uses little of it.

## What the backends do about the stack

The backends don't check the depth. What they do is make sure an overflow they didn't expect faults cleanly instead of jumping over the guard page. A frame of a page or more is reserved a page at a time, touching each page in order, because Windows commits its stack one guard page at a time and every system needs the fault to land on the guard page. [code-generation.md](code-generation.md#frames-and-stack-probes) explains the probes. The runtime's own large frames probe the same way on x86-64, where `build.zig` builds the runtime image with stack checking: a frame such as the 64 KiB copy buffer of `node:fs` or `node:zlib`, reserved in one subtraction and first touched near its bottom, would jump over the Windows guard page and fault on a stack that still had room to grow. Zig refuses stack checking on aarch64, which has no Windows target, so the aarch64 runtime image has no probes.

## What isn't covered

Only the paths above check the stack, and `inspect`, which checks it at each object it prints. Where the stack runs out, `inspect` writes `[Object: Inspection interrupted prematurely. Maximum call stack size exceeded.]` in place of that object, as node does, and goes on with the values beside it. Other runtime code that recurses without calling JavaScript has no check of its own. If native code ever runs past the guard page, the process ends with the operating system's stack overflow fault, not a `RangeError`.

## Changing it

- To change how deep a program may recurse, change the budgets or `coroutine_stack_margin` in `stack-limit.zig`. The main budget must stay below the main stack size each operating system gives, with room for throwing.
- If you change the main stack reserve in `pe-file.zig`, change `main_stack_budget_windows` with it.
- If you change `coroutine.stack_length` or `guard_length`, check that the margin still leaves the coroutine a useful stack.
- New runtime code that recurses through objects or values without calling JavaScript for each level should use `enter_native` and `leave_native`.

## Tests

- `stack-limit.test.zig` checks the budgets, the limit on the main stack and on a coroutine, and that `check_stack` and `enter_native` throw past the limit.
- `inspect.test.zig` inspects objects, arrays, maps, sets and class instances nested past the limit and checks the text that stands in for the rest. No example does, because node's own outcome depends on the stack its build has: node on Windows can end the program there with an uncaught error. `examples/node/util/deep-values.js` compares values nested 300 levels deep with node.
- `examples/language/error-propagation/stack-overflow.js` overflows through plain recursion, through recursion with a `finally` block and through a getter that reads itself, catches each `RangeError` and shows the program carries on. The smoke tests run it on every target and compare its output with node's.
