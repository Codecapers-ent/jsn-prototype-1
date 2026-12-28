# Threads

A jsn program can run its functions on several processor cores at once with the `jsn:threads` module. Threads are protected from each other: each has its own memory, so one thread can't change an object while another reads it. They work together by passing values.

```ts
import { spawn } from "jsn:threads";

function countPrimes(from: number, to: number): number {
  let count = 0;
  for (let n = Math.max(from, 2); n < to; n++) {
    let prime = true;
    for (let d = 2; d * d <= n; d++) if (n % d === 0) { prime = false; break; }
    if (prime) count++;
  }
  return count;
}

const halves = [spawn(countPrimes, 0, 500_000), spawn(countPrimes, 500_000, 1_000_000)];
const counts = await Promise.all(halves.map((thread) => thread.join()));
console.log(counts[0] + counts[1]);
```

Threads are for work that keeps the processor busy, such as parsing, compressing or searching. Waiting for files, timers and the network doesn't need them, because the event loop already does other work meanwhile.

## Starting a thread

`spawn(work, ...args)` starts a thread that calls `work` with the arguments, and gives a `Thread`:

| Member | What it does |
| --- | --- |
| `thread.join()` | Gives a promise for what `work` returns. When `work` is async, it waits for the result. When `work` throws, the promise rejects with the error. |
| `thread.stop()` | Ends the thread before it is done. `join()` then rejects. |
| `thread.id` | The thread's number. The main thread is 0. |

The program ends when the main thread and every other thread are done. An error that no `join()` picks up is reported as an unhandled rejection.

`availableThreads()` gives the number of threads the machine can run at once.

### What a thread can use

`work` can use:

- its parameters and its own variables;
- imports;
- the functions, classes and constants at the top level of its module.

It has its own copy of every module it uses, evaluated when the thread first needs it, so a counter in a module counts for each thread by itself. Any other variable from outside is a compile error, because the thread couldn't see it change:

```
error: a thread can't use "limit", a variable of the function around it
  --> src/main.ts:5:45
   |
 5 |   const thread = spawn(() => countPrimes(0, limit));
   |                                             ^^^^^ belongs to another thread
   |
help: pass it as an argument: spawn((limit) => countPrimes(0, limit), limit)
```

## Passing values

Arguments, results and messages are copied by the rules of `structuredClone`: objects, arrays, maps, sets, dates, typed arrays and errors all arrive as copies. Functions can't be passed.

A large `ArrayBuffer` can be moved instead of copied. The sender's buffer is empty afterwards:

```ts
await sender.send(pixels, { transfer: [pixels] });
```

## Channels

A channel carries messages between threads. `channel()` gives its two ends, and either can be passed to another thread:

```ts
import { channel, spawn, type Sender } from "jsn:threads";

const { sender, receiver } = channel<string>();

const thread = spawn(async (sender: Sender<string>) => {
  for (const name of ["one", "two", "three"]) await sender.send(name);
  sender.close();
}, sender);

for await (const name of receiver) console.log(name);
await thread.join();
```

| Member | What it does |
| --- | --- |
| `sender.send(value)` | Copies the value into the channel. The promise resolves when there is room for it. |
| `sender.close()` | Says that nothing more is coming. |
| `sender.clone()` | Makes another sender for the same channel, so that several threads can send. |
| `receiver.receive()` | Gives a promise for the next value, or `undefined` once the channel is closed and empty. |
| `for await (const value of receiver)` | Reads every value until the channel closes. |

A channel holds up to 64 values that nobody has read yet, so a fast sender waits for a slow receiver. `channel({ capacity: 1000 })` sets another number.

An end that is passed to another thread moves there, and using it from the old thread throws.

## A shared value

A `Mutex` keeps one value that every thread can reach, one at a time:

```ts
import { Mutex, spawn } from "jsn:threads";

const totals = new Mutex({ files: 0, bytes: 0 });

async function scan(totals: Mutex<{ files: number; bytes: number }>, sizes: number[]) {
  for (const size of sizes) {
    await totals.update((t) => ({ files: t.files + 1, bytes: t.bytes + size }));
  }
}

await Promise.all([spawn(scan, totals, [10, 20]).join(), spawn(scan, totals, [30]).join()]);
console.log(await totals.read()); // { files: 3, bytes: 60 }
```

- `update(change)` waits for its turn, calls `change` with a copy of the value, and stores what it returns. When `change` throws, the value stays as it was.
- `read()` gives a copy.

`change` can't be async, so no thread can hold the value while it waits for something else, and two threads can't wait for each other for ever.

## Shared memory

A `SharedArrayBuffer` passed to a thread is the same memory in both, for code that manages it with `Atomics`. It is the one way for threads to change the same bytes at once, so it is also the one place where data races can happen. [security.md](security.md#sharedarraybuffer-and-atomics) says more.

## Threads or workers

`Worker` of `node:worker_threads` works too, for code written for Node.js. The differences:

| | `jsn:threads` | `Worker` |
| --- | --- | --- |
| Starts with | A function | A file |
| Runs in | A thread of the program | A process of its own |
| Passes values by | Arguments, results, channels and a `Mutex` | `postMessage` |
| Shares a `SharedArrayBuffer` | Yes | No |

[worker-threads.md](worker-threads.md) explains workers.
