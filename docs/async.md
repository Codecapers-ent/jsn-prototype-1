# Coroutines, promises and the event loop

Generators, async functions, async generators and module bodies with top-level `await` stop in the middle of their machine code and go on later from the same place. jsn does this with coroutines: each such body runs on a stack of its own, and the runtime switches stacks at `yield` and `await`. Promises and their jobs, and an event loop modelled on node's, decide when each body goes on. This doc explains how all of it works, for someone about to change it. [runtime.md](runtime.md) gives the overview.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/runtime/coroutine.zig` | Coroutine stacks, the stack switch in assembly, the stack pool and the scan of suspended stacks. |
| `src/runtime/async-function.zig` | Async functions, and what generators share with them: the coroutine object, running a body, `await`. |
| `src/runtime/generator.zig` | Generators and async generators: `next`, `throw` and `return`, `yield`, `yield*` and the async generator's request queue. |
| `src/runtime/iteration.zig` | Iterator records for `for`-`of`, spread, destructuring and `yield*`, async iteration, and `for`-`in` keys. |
| `src/runtime/promise.zig` | Settling and resolving promises, reactions, capabilities, the job queue and the tracking of unhandled rejections. |
| `src/runtime/builtins/promise.zig` | The `Promise` constructor and prototype and the combinators. |
| `src/runtime/event-loop.zig` | The event loop: microtasks, timers and immediates. |
| `src/runtime/builtins/timer.zig` | `setTimeout`, `setInterval`, `setImmediate`, their clear functions, `queueMicrotask`, and the `Timeout` and `Immediate` prototypes. |
| `src/runtime/builtins/iterator.zig` | The iterator prototypes, the `Iterator` helpers, and the prototypes of generators, async generators and async functions. |

## Coroutines

A coroutine is a stack of its own. `create_coroutine` takes a stack from the pool, or maps a new one, and writes a first frame on it so that the first switch to it lands in `start_trampoline`, which jumps to the coroutine's entry function with a return address of 0. The entry function never returns, and the 0 marks the outermost frame, so a stack unwinder, such as the one the debug allocator runs for each block the unit tests allocate, ends at the entry function instead of unwinding into the trampoline, which has no frame of its own.

```mermaid
flowchart TB
    subgraph mapping["One coroutine mapping"]
        direction TB
        record["Coroutine record, at the top<br>saved stack pointers, resumer, state, owner"]
        stack["256 KiB stack, growing down"]
        guard["Guard pages, no access"]
        record --- stack --- guard
    end
```

- **The record.** The `Coroutine` record sits at the top of its own mapping, so the stack starts just below it. It holds the coroutine's saved stack pointer, the stack pointer of the code that resumed it, the coroutine that resumed it (or 0 for the native stack), its state (fresh, running, suspended, finished) and its owner, the generator or async function object it runs for.
- **Switching.** `switch_stack` is a naked assembly routine. It pushes the callee-saved registers, stores the stack pointer, loads the other stack's pointer and pops that stack's registers: `rbp`, `rbx` and `r12` to `r15` on x86-64, and `x19` to `x30` and `d8` to `d15` on aarch64. It uses the System V convention on x86-64 on every operating system, because it saves exactly that convention's registers.
- **Resuming and suspending.** `resume_coroutine` switches to a coroutine and returns when it suspends or finishes. `suspend_coroutine` switches back to whoever resumed it. Coroutines can resume one another, so the chain of resumers can run through several stacks down to the native one.
- **The pool.** A finished coroutine's stack goes to a pool of up to 16, so a program that makes many short-lived generators maps few stacks. A stack past that is unmapped.
- **The collector.** A suspended coroutine's stack holds values its frames still use, so the collector scans it when it marks the owner object, and scans the stacks of every resumer of the running coroutine. [garbage-collection.md](garbage-collection.md#coroutine-stacks) explains this.
- **Depth.** [stack-limits.md](stack-limits.md) explains the guard, the margin and how deep code may recurse on a coroutine stack.

## Coroutine objects

Generator objects, async generator objects and the hidden object behind each async function call share one layout, `CoroutineObject`: the coroutine's address (0 before it starts and after it ends; a generator that binds its parameters at its call starts it then), a state (`suspended_start`, `suspended_yield`, `executing`, `completed`, `awaiting_return`, and `starting` while a call binds the parameters), the function, `this` and a copy of the arguments, the promise, the async generator's request queue, and a transfer value and kind, which carry a value into the body when it resumes and out of it when it stops.

The coroutine is made the first time the body runs. `coroutine_entry` calls the compiled body through `invoke_code` with the saved `this` and arguments, then `finish_body` records how it ended: it settles an async function's promise, completes an async generator's current request, or leaves a generator's result in the transfer fields. The stack goes back to the pool as soon as the body ends.

## Async functions

Calling an async function makes its coroutine object and its promise and runs the body at once, until its first `await` or its end, then returns the promise.

```mermaid
sequenceDiagram
    participant Caller
    participant Body as Body, on its coroutine
    participant Jobs as Job queue
    Caller->>Body: Call: make the promise, start the coroutine
    Body->>Body: Run until await x
    Body->>Jobs: PromiseResolve(x), add an await reaction
    Body-->>Caller: Suspend, and the call returns the promise
    Jobs->>Body: Reaction job: resume with the value or the reason
    Body->>Body: Run to the end
    Body-->>Jobs: Settle the promise, queue its reactions
```

`await_value` calls PromiseResolve on the value, so awaiting a native promise reuses it, and adds a reaction whose `awaiting` field names the coroutine object instead of a handler. When the promise settles, the reaction job calls `resume_after_await`, which puts the value or the reason in the transfer fields and resumes the coroutine. `await` then returns the value, or throws the reason inside the body, where the body's own `catch` and `finally` run. An `await` outside a coroutine throws a `SyntaxError`, though the parser already refuses one there.

## Generators

Calling a generator function binds its parameters, then makes the generator object, whose prototype is the function's `prototype` property. The rest of the body starts at the first `next()`. The specification's EvaluateGeneratorBody and EvaluateAsyncGeneratorBody run FunctionDeclarationInstantiation before they make the object, so an error in a default or a pattern is thrown by the call, a default's side effects happen at the call, and the call reads `prototype` after the parameters. `create_generator` in `generator.zig` does this in one of two ways:

- **A simple parameter list** (plain names, as the FunctionInfo's simple-parameters flag records) binds nothing anyone could see, so the call makes the object at once and runs nothing; the whole prologue, parameters included, runs at the first `next()`, and no stack is mapped for a generator that is never stepped.
- **Any other parameter list.** The compiler ends the function's prologue, after the parameters and the hoisted functions, with a call of `jsn_generator_start` (`binds_parameters_at_call` in `lower-functions.zig`). The call makes the object with a null prototype in the `starting` state and starts its coroutine at once. The prologue runs to `jsn_generator_start`, which sets `suspended_start` and suspends, and the call then reads `prototype` and returns the object. When the prologue throws instead, `finish_body` leaves the error in the transfer fields, without touching an async generator's queue, and the call throws it. A `throw()` or `return()` before the first `next()` completes the generator without resuming it and gives its stack back to the pool (`__complete_unstarted`).

The compiler and the runtime decide which way from the same test, so a change to one must change the other.


- **next, throw and return.** `generator_resume` follows the specification's GeneratorResume and GeneratorResumeAbrupt: it puts the completion in the transfer fields, resumes the coroutine and returns the iterator result of where the body stopped. A generator that hasn't started and gets `throw()` or `return()` completes without running.
- **yield.** `yield_value` puts the value in the transfer fields and suspends. When the generator resumes, `unwrap_resumption` turns the completion into the result of `yield`: the value of `next()`, a throw for `throw()`, or a return completion for `return()`.
- **return() inside the body.** A return completion travels like an exception: the value is pending, and `pending_is_return` tells `catch` blocks to pass it on rather than catch it, so `finally` blocks run and the body ends with the value.
- **yield\*.** `yield_delegate` passes `next`, `throw` and `return` through to the inner iterator until it is done, and returns its final value.

## Async generators

An async generator's `return value` awaits the value where the statement stands: the compiler adds a `jsn_await` after the value (`lower_statement` in `lower-statements.zig`), so a rejected promise is thrown inside the `try` block around the `return`, and its `catch` and `finally` blocks run. A bare `return` and the end of the body await nothing, so `finish_body` completes the request with the value as it is, a turn sooner than a `return` of a value.

An async generator combines both. `async_generator_enqueue`, behind `next`, `throw` and `return`, queues a request with its own promise and runs the generator if it is idle. `async_generator_yield` awaits the value, completes the oldest request with `{ value, done: false }`, then takes the next request at once if one is queued, or suspends until one comes. `async_generator_drain` serves the queue while the generator is idle: it resumes it for a request it can take, completes the requests of a finished generator, and awaits the value of a `return()` on a finished one.

## Iteration

`for`-`of`, spread, destructuring and `yield*` work through an iterator record object: the iterator, its `next` method, whether it is done, and whether it is sync, async, or sync used by `for await`.

- **Arrays.** When the value is an array whose `Symbol.iterator` is still the original `Array.prototype.values` and whose iterator prototype's `next` is the original, `get_iterator` marks the record as a plain array and steps through the elements directly, with no iterator object and no result objects. Replacing either method turns the shortcut off. `yield*` never uses it, because it calls the iterator's methods itself.
- **Async.** `for await` uses `Symbol.asyncIterator`, or else a sync iterator, which `iteration.__step_sync_as_async` wraps as the specification's async-from-sync iterator does. Each step makes a promise with `__sync_as_async_next`, which calls the sync iterator's `next`, resolves the value as a promise (PromiseResolve, which reads a promise's `constructor`) and settles the promise a turn later through two native closures: `__sync_as_async_unwrap` makes `{ value, done }`, and `__sync_as_async_close` closes the sync iterator when the value is a promise that rejects and the result was not done. When `next` throws, gives no object, or reading `done` or `value` throws, the sync iterator is closed first, as V8 does though the specification does not ask for it (`__sync_as_async_result`), and the promise rejects instead of the step throwing. The loop then awaits the promise, so each step takes two turns and two `constructor` reads for a promise value, as AsyncFromSyncIteratorContinuation and the loop's Await do, and the record stays done after a throw, so the loop does not close the iterator again. `yield*` in an async generator over a sync iterator does the same in `generator.yield_delegate` for a value from `next` or `throw` that can't be awaited, but not for one from `return`, as AsyncFromSyncIteratorContinuation's closeOnRejection says.
- **Closing.** `close_iterator` calls `return` for a normal exit and throws if it throws or gives a non-object. On an async-from-sync record it also reads `done`, awaits `value` and awaits once more, as AsyncIteratorClose does through the async-from-sync wrapper's `return`, so later reactions run in the same turn as in node. `close_on_throw` calls it for a throw and keeps the original exception.
- **for-in.** `for_in_create` collects the enumerable string keys of the object and its prototypes, each once, own keys first, and `for_in_step` skips keys deleted since the loop started.

## Promises

A promise object holds its state, its result, and an array of reactions waiting on it. A reaction is fulfill or reject, with a handler and the capability of the derived promise, or with the coroutine object an `await` resumes.

- **Settling.** `fulfill_promise` and `reject_promise` set the state and queue one job for each reaction of the matching type, then drop the reactions.
- **Resolving.** `resolve_promise` rejects a promise resolved with itself, fulfills it with a value that isn't a thenable, and otherwise queues a job that calls the thenable's `then` with new resolving functions, as NewPromiseResolveThenableJob does.
- **Capabilities.** When the derived promise is an intrinsic `Promise`, its capability holds no resolve and reject functions, and the runtime settles the promise directly. For a subclass, `new_capability` constructs it with an executor that captures them, so subclasses see every call the specification makes.
- **then.** `perform_then` adds the reactions, or queues one at once when the promise has already settled.
- **Unhandled rejections.** A promise rejected with no reaction joins `unhandled_rejections`, and leaves it when a handler is added. Once the job queue drains, the first one left ends the program with `Uncaught` and the reason, as node does.
- **Promise hooks.** `node:v8`'s `promiseHooks` sets the four functions V8's `SetPromiseHooks` takes in `Runtime.promise_hook_init`, `promise_hook_before`, `promise_hook_after` and `promise_hook_settled`, undefined when none is set. `create_promise` calls the init hook with the new promise and `Runtime.promise_hook_parent`, the promise it derives from, which `Promise.prototype.then` sets to the promise it was called on, `perform_then` to the promise an `await` waits on, and `await_value` to the async function's own promise for the promise it makes of a value; `create_promise` clears it. `settle_promise` calls the settled hook, and `run_reaction_job` and `run_thenable_job` call the before and after hooks around the job, with the derived promise of the reaction or the promise being resolved. `run_promise_hook` keeps any pending exception aside around the call, and what a hook throws goes to the process global's uncaught hook through `trigger_uncaught_exception`, as node's `triggerUncaughtException`, ending the program when nothing takes it. [v8.md](v8.md#promisehooks) explains the module's side.

### Jobs

The job queue is one list, run from its head. A job is a promise reaction, a thenable resolution, or a plain callback: a `queueMicrotask` callback or a `FinalizationRegistry` cleanup. `run_jobs` runs them in order, including the jobs they queue, until the queue is empty, then clears the list. A callback that throws is an uncaught exception, while a reaction or thenable job that throws rejects its promise.

## The event loop

`run_program` calls `run_event_loop` once the module graph has been evaluated. The loop follows node's, which runs on libuv, so a program's lines come out in the order node prints them.

```mermaid
flowchart TB
    start([Module graph evaluated]) --> drain0["Drain microtasks"]
    drain0 --> timers0["Run the due timers"]
    timers0 --> alive{"A referenced timer<br>or an immediate left?"}
    alive -- no --> done([Return to run_program])
    alive -- yes --> wait["Sleep until the next timer is due,<br>unless an immediate or a port message waits"]
    wait --> ports["Deliver the waiting MessagePort messages"]
    ports --> immediates["Run the immediates queued before this turn"]
    immediates --> closes["Run the close callbacks of closing ports"]
    closes --> timers["Run the due timers"]
    timers --> alive
```

Every timer and immediate callback is followed by a drain of the microtasks, and an uncaught exception or an unhandled rejection from any of them ends the loop.

- **The clock.** `update_loop_time` reads whole milliseconds of the monotonic clock since the runtime started, each time before the loop runs the timers, and `get_libuv_now`, node's `binding.getLibuvNow()`, reads it afresh whenever a timer is set, refreshed or about to repeat, since node's `Environment::GetNowUint64` calls `uv_update_time` before `uv_now`. So a timer set late in a long turn starts when it is set, not when the turn began.
- **Timers.** `setTimeout` and `setInterval` take a delay from 1 ms to 2^31 - 1 ms, and anything else becomes 1, as node's `Timeout` does. Timers live in reusable slots. Timers of the same duration wait in one list in the order they started, and the lists wait in a binary min-heap ordered by expiry, then by list id. `run_timer_list` runs a list's due timers in order and, at the first that isn't due, puts the list back with a new id. A repeating timer starts again from the clock read just before its callback was called, as `listOnTimeout` reads `getLibuvNow()` there.
- **Immediates.** `setImmediate` callbacks wait in a queue. `run_immediates` runs the ones queued before it started, so callbacks queued during the run wait for the next turn.
- **Message ports.** In the poll phase, after the wait, `run_port_messages` calls the `message_hook` `node:internal/globals/messaging` set, which delivers the messages waiting on each `MessagePort` that was sent one, the ports in the order they were made, one callback at a time with the ticks and microtasks drained after each, as node's `uv_async_t` callbacks run. After the immediates, `run_port_closes` runs the close callbacks of the ports closing, last closed first, as libuv runs its closing handles. A referenced open port, and a closing one, keep the loop alive, and the loop does not sleep while a port has messages or a close waiting.
- **ref and unref.** A timer counts toward keeping the loop alive until `unref()`. The loop ends when no referenced timer and no immediate is left.
- **Exit.** `run_program` then reports an uncaught exception or rejection with exit code 1, warns and exits with code 13 if the entry module's top-level `await` never settled, and otherwise exits with code 0. [runtime-abi.md](runtime-abi.md#evaluation) explains the warning.

There is no I/O: no sockets or files wait in the loop, and there is no `process.nextTick`, because jsn has no `process` object.

## Changing it

- **A new kind of suspendable body.** Give it a `FunctionKind`, run it through `create_coroutine_object` and `run_coroutine`, and teach `finish_body` how its completion settles.
- **The stack switch.** `switch_stack`, `start_trampoline` and the first frame in `__create_coroutine_initial_frame` must agree on the order of the saved registers, on both processors.
- **Job and timer order.** The smoke tests compare the order of every line with node's, so a change to when jobs, timers or immediates run shows up there first.

## Tests

Each runtime file here has unit tests in the file of the same name ending in `.test.zig`. The event loop's tests stop the clock with the platform's `test_monotonic_nanoseconds` and move it by hand rather than wait. The examples in `examples/async/` and `examples/async-functions/` run in the smoke tests on every platform and must write exactly what node v26 writes, in the same order, with the same exit code. [testing.md](testing.md) explains each kind of test.
