# Errors and call stacks

An error from jsn says what went wrong, shows the code it is about, and suggests a fix when there is a likely one. The form is the same for a mistake the compiler finds and for an error while the program runs. [error-handling.md](error-handling.md) explains how it works inside, with [an example](error-handling.md#example-messages) of each kind of message.

## Compile errors

```
error: "./cart.ts" has no export named "total"
  --> src/main.ts:1:10
   |
 1 | import { total } from "./cart.ts";
   |          ^^^^^ not exported by "./cart.ts"
   |
help: "./cart.ts" exports "totalPrice". Did you mean that?
```

1. **What is wrong**, in one line.
2. **Where**: the file, the line and the column, both counted from 1. Most terminals and editors open the file from it.
3. **The code**, with the part that is wrong marked, and a few words beside the mark.
4. **Help**, when jsn knows a likely fix.

When a second place matters, the error shows it too:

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

A mistake in a data file, such as a comma missing from a `.json` file, is shown the same way.

jsn reports every error it finds in one go, in load order: the entry file's first, then those of the files it imports. A mistake that follows from another is left out, so each error is worth reading. The last line counts them, such as `2 errors in 2 files. No executable was written.` jsn exits with code 1.

### On one line

```sh
jsn --error-format=short main.ts app
```

```
src/main.ts:1:10: "./cart.ts" has no export named "total"
```

`--error-format=short` prints `<file>:<line>:<column>: <message>`, for editors and scripts. It works with every command that compiles.

## Errors while a program runs

An error that no code catches ends the program with exit code 1, and is printed with the code and the calls that led to it:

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
   4 more calls inside packages and Node.js modules (JSN_FULL_STACK=1 shows them)
```

- **The program's own calls** are listed. The ones inside packages and built-in modules are counted, and `JSN_FULL_STACK=1` in the environment lists them all.
- **An `await` doesn't cut the stack.** The functions that were waiting are listed too, marked `async`.
- **An error with a `cause`** is followed by the cause, in the same form.
- **A rejected promise** that nothing handles is reported the same way.
- **The error's own properties**, such as `code` and `path`, are listed under it.

Everything goes to standard error. It has colours on a terminal and none in a file or a pipe, and `NO_COLOR=1` turns them off.

### In an executable

An executable knows the function, file, line and column of each call. It holds none of the source text, so the lines of code are shown only when the source files are there to read. On another machine the error has its message, its place and its call stack.

`jsn run` and `jsn test` always show the code.

## In the program

`error.stack` is text in the form Node.js gives, because programs and packages read it. `error.message`, `error.name` and `error.code` are Node.js's too. Only the printed report is jsn's own.

`process.on("uncaughtException")` and `process.on("unhandledRejection")` work as in Node.js. A program that handles an error prints what it likes.

## In tests

A failed test shows the assertion, what it expected and what it got:

```
fail: cart > adds the prices
  --> src/cart.test.ts:5:52
   |
 5 |   expect(totalPrice([{ price: 2 }, { price: 3 }])).toBe(6);
   |                                                    ^^^^ expected 6, received 5
```
