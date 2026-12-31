# How error handling works

This doc explains how jsn finds, carries and prints errors: first in the compiler, then in the runtime of a compiled program, for someone about to change either. It ends with [examples](#example-messages) of the messages. [errors.md](errors.md) explains the messages for people who use jsn.

An error is one of two kinds, and they share only how they are printed:

| | Compile error | Run-time error |
| --- | --- | --- |
| What it is | A mistake in the source that stops the program from being built. | A JavaScript exception: any value a program throws, or an error the runtime throws for it. |
| Found by | The tokenizer, the parsers, the loader, the module linker or the linker. | The program's own `throw`, or a runtime function. |
| Carried as | A `Diagnostic`, and a Zig error up to `main.zig`. | A JavaScript value in the runtime state, and an exception marker returned from each call. |
| Can the program catch it? | No, except in a module that only `import()` or `require` reaches. | Yes, with `catch`, a promise or a process event. |
| Exit code when nothing takes it | 1, and no executable is written. | 1 |

```mermaid
flowchart LR
    subgraph compile["Compile time"]
        stages["Tokenizer, parsers,<br>loader, linkers"] --> diagnostic["Diagnostic"]
    end
    subgraph run["Run time"]
        throw["throw, or a runtime function"] --> pending["Pending exception"] --> uncaught["Nothing caught it"]
    end
    diagnostic --> print["The report:<br>what, where, the code, help"]
    uncaught --> print
    print --> stderr["Standard error"]
```

## In the compiler

### Who finds what

| Stage | What it finds | Where the code is |
| --- | --- | --- |
| Tokenizer | A string, template, comment or regular expression with no end, a bad escape or number, a character no token starts with. | `__fail` in `src/lib/tokenizer.zig` |
| Parsers | Everything the grammar refuses, and the early errors of the specification, such as `await` where it can't stand. A regular expression's pattern is checked here too. | `fail` in `parser.zig` and in `ts-parser.zig`, called from the `parse-*.zig` and `ts-parse-*.zig` files; `regexp-validator.zig` |
| Scope checks | A name declared twice, an export of a name that isn't declared, an export name used twice. | `parse-scopes.zig`, `ts-parse-scopes.zig` |
| Loader | An import of a file that isn't there or can't be read, a JSON file that isn't valid JSON, `import.meta` in a CommonJS module. | `__compile_first_load_error` and the messages beside it in `src/lib/compiler.zig` |
| Module linker | An import of a name the module doesn't export, or exports twice through `export *`, and a source phase import. | `src/lib/module-linker.zig` |
| Linker | A program past the size limit of its target, and a runtime function that isn't there, which is a fault in jsn. | `src/lib/linker.zig` |

Scope analysis and lowering find no errors of the program's: by then it is known to be valid. TypeScript's types are erased, not checked, so a type error is never reported.

`eval(...)` is refused by the parser, as [language.md](language.md#what-compiles) explains.

### How a compile error travels

A stage that finds an error fills in a `Diagnostic` and returns a Zig error. `src/lib/diagnostic.zig` holds the types:

- **`Diagnostic`** holds a location, the line and the byte column from 1, and a message. The tokenizer and the parsers fill it in with `fail` and return `error.InvalidSyntax`.
- **`ModuleDiagnostic`** adds which module it is in. The stages that work on every module at once fill this in and return `error.InvalidProgram`.
- **`ErrorReport`** in `compiler.zig` holds a copy with the module's path, which outlives the modules. `main.zig` prints it and exits with code 1.

```mermaid
sequenceDiagram
    participant W as A load worker
    participant C as compile, on the calling thread
    participant M as main.zig
    W->>W: the parser calls fail, which fills in the Diagnostic
    W->>C: LoadReport with the outcome invalid_syntax
    C->>C: __compile_record_report keeps it with the file
    C->>C: every file is loaded, __compile_load_order walks the imports
    C->>M: ErrorReport and error.InvalidSyntax
    M->>M: print it, exit with code 1
```

Workers finish in any order, so none of them prints. The compiler waits until every file is loaded, then walks the imports in [load order](front-end.md#load-order), so the same files always give the same errors in the same order. Within a file, a bad import comes before the file's own syntax error, because the parser read the import first.

### Errors in a module only import() reaches

Node.js loads such a module when the `import()` runs, so a mistake in it only rejects that promise. jsn does the same. The mistake becomes a `LoadFailure`, the program is still built, and the executable holds the message. When the `import()` or `require` runs, it fails with a `SyntaxError`, or a `TypeError` for a file that isn't there. [front-end.md](front-end.md#modules-that-cannot-run) explains it.

The message such an error has is the one-line form, `<file>:<line>:<column>: <message>`.

### Errors about the command

What isn't about the program's source starts with `jsn:` and shows no code:

| Mistake | Message | Exit code |
| --- | --- | --- |
| The arguments are wrong. | What is wrong with them, then the usage. | 2 |
| The entry file can't be read. | `jsn: Cannot read 'main.ts': FileNotFound. Check that the file exists and can be read.` | 1 |
| The executable can't be written. | `jsn: Cannot write 'dist/app': ...` | 1 |

### What a compile error report holds

A report has more than a message and a place, so a `Diagnostic` holds these too:

| Part | What it is |
| --- | --- |
| Range | The end of the wrong code as well as its start, so the mark covers the whole of it. |
| Label | A few words beside the mark. |
| Other places | Ranges with labels of their own, in the same file or another, such as the first declaration of a name declared twice. |
| Help | What to do about it, when there is a likely fix. |

The message, the label and the help are written where the error is found, because that code knows most. Names in them come from the program, so they are built text, owned by the module's memory and copied into the `ErrorReport`.

Suggestions come from a list of candidates and one rule: the closest name, when at most a third of its letters differ. The candidates are a module's exports for a wrong import, the names in scope for a name that isn't declared, the files in the folder for a wrong path, and the installed packages for a wrong package.

### Several errors at once

The parser goes on after a syntax error, so that one compile shows every mistake:

- It skips to the next place a statement can start: past the next `;`, a `}` that closes the block it is in, or a line that starts with a keyword that begins a statement.
- An error at a place it already skipped, or about a name whose declaration was wrong, is left out, because it only follows from the first.
- Every file is parsed, whatever is wrong in the others. Names are linked only between files that parsed.
- After 20 errors the rest are counted, not shown.

### Printing a compile error

The printer opens the source file again and reads only the lines it shows, because the compiler [never keeps a whole file](how-it-works.md#memory). It writes the message, the place, the lines with their marks, then the help. A tab is shown as spaces, a line longer than the terminal is cut around the mark, and columns count characters on the screen, so the mark is in the right place after a tab or an emoji.

`--error-format=short` and `--parse` print one line for each error, from the location and the message alone.

## In the runtime

### Throwing

A compiled function and a runtime function throw the same way. The thrown value goes in `pending_exception` in the runtime state, and the function returns `exception_value`, a value no JavaScript code can hold.

- **In compiled code**, each call that can throw is followed by one compare with that value and a jump to the nearest handler: the `catch`, the `finally`, or the exit that returns the marker to the caller. [code-generation.md](code-generation.md#exceptions) explains it. Nothing is unwound, and code that doesn't throw pays only for the compare.
- **In the runtime's Zig code**, a function that can throw returns `Thrown!Value`. `throw_value` stores the value and returns `error.Thrown`, `try` passes it on, and `result_of` and `checked` change between the two forms where Zig code and compiled code meet.
- **`catch`** takes the value out of the runtime state. **`finally`** keeps it aside, runs, and throws it again.
- **In async code**, the exception rejects the function's promise, and `await` throws it again in the function that waits, as [async.md](async.md) explains.

### The errors the runtime makes

`src/runtime/errors.zig` makes the runtime's own errors: `throw_type_error`, `throw_range_error` and the others, with helpers that put a property's name or a value in the message.

The messages are V8's, word for word, because programs read `error.message` and compare it. A new one is copied from V8's source, never worded here. The errors of Node.js's modules have node's codes and messages from `node-errors-codes.zig` and `node-errors-messages.zig`, as [node-modules.md](node-modules.md#errors-with-a-code) explains.

So the runtime never adds its own advice to a message. The label and the help in a printed report are worked out when it is printed.

A deep recursion throws `RangeError: Maximum call stack size exceeded` before the native stack ends, as [stack-limits.md](stack-limits.md) explains. A program that runs out of memory can't go on, so it ends at once with `Fatal: the runtime ran out of memory.`

### When nothing catches an error

Every exception that leaves the entry module, a timer, a callback or a job comes to `settle_uncaught` in `src/runtime/runtime.zig`, and so does the reason of a rejected promise nothing handled by the time the microtasks have run:

```mermaid
flowchart TD
    thrown["An exception nothing caught"] --> hook
    rejected["A rejection nothing handled"] --> event{"'unhandledRejection'<br>listener?"}
    event -->|yes| carry["The program carries on"]
    event -->|no| hook{"'uncaughtException' listener<br>or capture callback?"}
    hook -->|"yes"| carry
    hook -->|"it throws"| seven["Report that error,<br>exit code 7"]
    hook -->|no| worker{"In a Worker?"}
    worker -->|yes| parent["The parent's Worker<br>gets an 'error' event"]
    worker -->|no| report["Report it, exit code 1"]
```

The order and the events are node's, as [node-modules.md](node-modules.md#the-process-global) explains.

| Exit code | When |
| --- | --- |
| 0, or `process.exitCode` | The program ended by itself. |
| 1 | An error nothing caught. |
| 7 | An `uncaughtException` listener threw. |
| 13 | A top-level `await` never settled. node's warning is printed, with the line. |

### Call stacks

An error keeps the calls that were running when it was made.

- **Finding them.** Compiled functions keep the frame pointer in a chain, so the runtime walks from the newest frame to the oldest and collects each return address. It does so only when an error is made, up to `Error.stackTraceLimit` frames, so calls themselves cost nothing extra.
- **Naming them.** The linker writes a table that gives, for each return address in compiled code, the function's name and the module, line and column of the call. Addresses are looked up when `stack` is first read or the error is printed, since most errors are caught and never shown.
- **Built-in functions** are in the table by name, such as `Array.map`, with no place in a file.
- **Async functions.** A function that waits at an `await` isn't on the stack. The runtime follows the promise to the function that awaits it, and lists that one with `async`, as V8 does.

`error.stack` is text in V8's form, `    at totalPrice (file:///shop/src/cart.ts:4:42)`. `Error.captureStackTrace` and `Error.stackTraceLimit` work as in node. The table holds names and numbers. It holds no source text.

### Printing an uncaught error

`report_uncaught` writes the report to standard error in one write, so that nothing else lands in the middle of it:

1. **The first line** is `error: Uncaught`, then the error's name and message. A thrown value that isn't an error is shown as `console.log` shows it.
2. **The place** is the newest frame in the program's own files, not in a package or a built-in module.
3. **The code** is read from the source file at that moment. When the file isn't there, or has changed since the program was compiled, the report leaves the code out.
4. **The label** says which part of the expression was the trouble. The report finds it from the code and the kind of error: for `Cannot read properties of undefined`, the part before the `.`.
5. **The call stack**, with calls inside packages and built-in modules counted at the end.
6. **The rest of the error**: its other properties, then its `cause`, or each error of an `AggregateError`, in the same form.

A report must never fail itself. When reading a property throws, that property is left out, and when the source can't be read, the report goes on without it.

## Example messages

Each example is a program with one mistake and what jsn prints.

### Compile errors

A bracket that isn't closed:

```
error: this array has no closing "]"
  --> src/main.ts:2:22
   |
 2 | const sizes = [10, 20;
   |                      ^ expected "," or "]"
   |
```

A string that isn't closed:

```
error: this string has no closing quote
  --> src/main.ts:1:14
   |
 1 | const name = "Sam;
   |              ^^^^^ starts here and runs to the end of the line
   |
help: a string over several lines goes between backticks: `...`
```

A name declared twice:

```
error: "price" is declared twice
  --> src/cart.ts:9:7
   |
 3 | const price = 10;
   |       ----- first declared here
   |
 9 | const price = 12;
   |       ^^^^^ declared again here
   |
```

An import of a name that isn't there:

```
error: "./cart.ts" has no export named "total"
  --> src/main.ts:1:10
   |
 1 | import { total } from "./cart.ts";
   |          ^^^^^ not exported by "./cart.ts"
   |
help: "./cart.ts" exports "totalPrice". Did you mean that?
```

A file that isn't there:

```
error: there is no file "./crat.ts"
  --> src/main.ts:1:23
   |
 1 | import { total } from "./crat.ts";
   |                       ^^^^^^^^^^^ looked for src/crat.ts
   |
help: there is a "./cart.ts". Did you mean that?
```

A package that isn't installed:

```
error: the package "zod" is not installed
  --> src/main.ts:1:19
   |
 1 | import { z } from "zod";
   |                   ^^^^^ not in any node_modules folder from src up
   |
help: add it with: jsn add zod
```

`await` in a function that isn't async:

```
error: "await" can only be used in an async function
  --> src/load.ts:2:16
   |
 1 | function load(path: string) {
   |          ---- this function is not async
 2 |   const text = await readFile(path, "utf8");
   |                ^^^^^
   |
help: make it async: async function load(path: string)
```

Code that would be made while the program runs:

```
error: eval is not supported: jsn compiles programs ahead of time
  --> src/main.ts:3:1
   |
 3 | eval(code);
   | ^^^^
   |
```

A mistake in a data file:

```
error: this JSON is missing a "," between two values
  --> src/settings.json:3:3
   |
 2 |   "port": 3000
   |               - a "," goes here
 3 |   "host": "localhost"
   |   ^^^^^^
   |
```

Two mistakes in one compile, with the count at the end:

```
error: a "const" needs a value
  --> src/main.ts:2:7
   |
 2 | const limit;
   |       ^^^^^ has no value
   |
help: give it one, or use "let": let limit;

error: "break" can only be used in a loop or a switch
  --> src/cart.ts:7:3
   |
 7 |   break;
   |   ^^^^^
   |

2 errors in 2 files. No executable was written.
```

The same two with `--error-format=short`:

```
src/main.ts:2:7: a "const" needs a value
src/cart.ts:7:3: "break" can only be used in a loop or a switch
```

### Errors while a program runs

A property of `undefined`:

```
error: Uncaught TypeError: Cannot read properties of undefined (reading 'price')
  --> src/cart.ts:4:36
   |
 3 | export function totalPrice(items: Item[], extra?: Item) {
 4 |   return sum(items.map(priceOf)) + extra.price;
   |                                    ^^^^^ "extra" is undefined here
   |
call stack, the latest call first:
   totalPrice   src/cart.ts:4:42
   checkout     src/main.ts:12:17
   main module  src/main.ts:20:1
```

A call of something that isn't a function:

```
error: Uncaught TypeError: cart.totl is not a function
  --> src/main.ts:5:18
   |
 5 | console.log(cart.totl());
   |                  ^^^^ undefined, because "cart" has no "totl"
   |
help: "cart" has a "total". Did you mean that?
call stack, the latest call first:
   main module  src/main.ts:5:18
```

A name that isn't there:

```
error: Uncaught ReferenceError: count is not defined
  --> src/main.ts:4:13
   |
 4 | console.log(count);
   |             ^^^^^ nothing has this name here
   |
call stack, the latest call first:
   main module  src/main.ts:4:13
```

A change to a constant:

```
error: Uncaught TypeError: Assignment to constant variable.
  --> src/main.ts:6:1
   |
 1 | const total = 0;
   |       ----- declared as a constant here
   |
 6 | total = 5;
   | ^^^^^ can't be changed
   |
help: declare it with "let" if it has to change
call stack, the latest call first:
   main module  src/main.ts:6:1
```

An error from the system, with its properties:

```
error: Uncaught Error: ENOENT: no such file or directory, open 'settings.txt'
  --> src/main.ts:3:14
   |
 3 | const text = readFileSync("settings.txt", "utf8");
   |              ^^^^^^^^^^^^
   |
   errno: -2
   code: 'ENOENT'
   syscall: 'open'
   path: 'settings.txt'
call stack, the latest call first:
   main module  src/main.ts:3:14
   1 more call inside Node.js modules (JSN_FULL_STACK=1 shows it)
```

An error with a cause, through async functions:

```
error: Uncaught Error: can't start the shop
  --> src/shop.ts:7:11
   |
 7 |     throw new Error("can't start the shop", { cause: error });
   |           ^^^^^^^^^
   |
call stack, the latest call first:
   async start  src/shop.ts:7:11
   main module  src/main.ts:3:1

caused by: Error: connection refused
  --> src/database.ts:9:9
   |
 9 |   throw new Error("connection refused");
   |         ^^^^^^^^^
   |
call stack, the latest call first:
   connect      src/database.ts:9:9
   async start  src/shop.ts:5:5
```

A rejected promise that nothing handles:

```
error: Uncaught Error: payment failed
  --> src/pay.ts:8:9
   |
 8 |   throw new Error("payment failed");
   |         ^^^^^^^^^
   |
   no code handled this promise's rejection
help: await the call in a try block, or give the promise a catch()
call stack, the latest call first:
   async pay    src/pay.ts:8:9
```

A thrown value that isn't an error has no call stack, because only errors keep one:

```
error: Uncaught 42
help: throw an Error, so that the report can say where it came from: throw new Error("...")
```

A recursion that never ends, with the calls that repeat counted:

```
error: Uncaught RangeError: Maximum call stack size exceeded
  --> src/tree.ts:3:10
   |
 3 |   return depth(node.parent);
   |          ^^^^^ calls itself without an end
   |
call stack, the latest call first:
   depth        src/tree.ts:3:10
   ... the same call 9 more times
```

An executable on a machine without the source files:

```
error: Uncaught TypeError: Cannot read properties of undefined (reading 'price')
  --> src/cart.ts:4:42
call stack, the latest call first:
   totalPrice   src/cart.ts:4:42
   checkout     src/main.ts:12:17
   main module  src/main.ts:20:1
```

## How this fits with matching Node.js

jsn does what node does wherever a program can see it. A program can't see the report of an error that ends it, so that is where jsn's own form goes:

| | The reference |
| --- | --- |
| `error.message`, `name`, `code`, `stack` and every other property | node, exactly |
| What `console.log(error)` and `util.inspect(error)` print | node, exactly |
| Exit codes, and which process events come in which order | node, exactly |
| Everything the program printed before the error | node, exactly |
| The report of an uncaught error | jsn's own form |
| Compile errors | jsn's own form. The line is the one node reports. |

The tests hold jsn to that:

- **The smoke tests** run each example in node and in jsn. When node's output ends with a crash report, `smoke_test_remove_crash_reports` in [smoke-test-lib.sh](../scripts/smoke-test-lib.md) takes the report out of both, from its first line to the end, and compares everything before it and the exit code. It knows jsn's report by its first line, `error: Uncaught`, so that line and the place of the report, last on standard error, can't change without changing the script.
- **The syntax error examples** in `examples/syntax-errors` are run with `node --check` and `jsn --parse`, and both must refuse the file on the same line. They read the one-line form. [test-syntax-errors.sh](../scripts/test-syntax-errors.md) explains it.
- **The link error examples** in `examples/modules/link-errors` must fail in both, before any module runs. They cover names that don't resolve and import attributes node refuses.
- **The JavaScript conformance checklist** looks for the name of the error, such as `TypeError`, in what jsn printed, so the report always names it as the specification does.
- **The parser check** reads `jsn --parse` and counts a refusal of `eval` only when its message is exactly `eval is not supported: jsn compiles programs ahead of time`.
- **The error examples** check the reports themselves, since node can't be their reference. Each is a program with one mistake and, beside it, the report jsn must print. The same program is run in node to check the exit code, the line and, at run time, the error's name and message.

## Adding or changing an error

For a compile error:

1. Call `fail` where the mistake is found, with the range of the wrong code, and say what is wrong in words a person who has never seen the grammar understands. Add a label, and help when there is a likely fix.
2. Make the same change in the other parser when it has the rule too, as [CLAUDE.md](../CLAUDE.md#keep-the-javascript-and-typescript-parsers-in-sync) asks.
3. Add an example program with the mistake and its report, and a unit test of the location and the message.

For a run-time error:

1. Take the message from V8's source, or from node's for a module of node's.
2. Free the text it is built from with `defer`, so that a call that throws halfway leaks nothing.
3. Add an example that catches it and prints its name and message, which the smoke tests compare with node, and one that doesn't, with its report.
