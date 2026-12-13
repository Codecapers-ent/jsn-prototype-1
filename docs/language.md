# The jsn language

jsn compiles a small subset of JavaScript. A program is one or more files, called modules. Each module declares functions that print lines with `console.log` and call other functions, and it can import functions that other modules export. The file given to the compiler is the entry module, and it ends with one call that starts the program.

The smallest program is `examples/hello.js`:

```js
function main() {
  console.log("Hello, world!")
}

main()
```

A function can call other functions in the same module, in any order of declaration. This is `examples/functions.js`:

```js
function main() {
  console.log("Start")
  greet()
  greet()
  finish()
}

function greet() {
  console.log("Hello")
  wave()
}

function wave() {
  console.log("*waves*")
}

function finish() {
  console.log("Done")
}

main()
```

A module can import functions that another module exports. This is `examples/imports/main.js`, which imports from `examples/imports/greetings.js` and `examples/imports/parting/farewells.js`:

```js
import { greet } from "./greetings.js"
import { farewell, signOff } from "./parting/farewells.js"

function main() {
  greet()
  farewell()
  signOff()
}

main()
```

A function can call itself, directly or through other functions. This is `examples/recursion.js`, where `ping` and `pong` call each other. The language has no conditions yet, so a function that calls itself never stops on its own: the program prints until the stack runs out (see [Meaning](#meaning)).

```js
function main() {
  console.log("ping and pong call each other until the stack runs out")
  ping()
}

function ping() {
  console.log("ping")
  pong()
}

function pong() {
  console.log("pong")
  ping()
}

main()
```

An import can go anywhere at the top level of a module: before, between or after its functions, and after the entry call. This is `examples/imports-anywhere/main.js`:

```js
import { first } from "./steps.js"

function main() {
  first()
  second()
  third()
}

import { second } from "./steps.js"

main()

import { third } from "./steps.js"
```

More examples show the other ways modules fit together, and each has a smoke test in `scripts/` that checks its `console.log` lines come out in order:

| Example | What it shows |
| --- | --- |
| `examples/import-cycle/main.js` | Two modules that import each other, with calls going back and forth between them. |
| `examples/call-chain/main.js` | A chain of calls through three imported modules, printing on the way in and on the way back out. |
| `examples/shared-module/main.js` | One module imported by three others, each calling the same function. |
| `examples/many-modules/main.js` | An entry module that imports many modules, each of which imports one more module that they all share. The compiler loads them in parallel, and its smoke test checks that every `--parallel` count gives the same executable. |

## Grammar

The grammar is in EBNF (ISO 14977). Text in double quotes is a terminal. `console`, `log` and `from` are identifiers whose text the parser checks.

```ebnf
entry_module         = { module_item } , entry_call , { import_declaration } ;
imported_module      = { module_item } ;
module_item          = import_declaration | function_declaration ;
import_declaration   = "import" , "{" , identifier , { "," , identifier } , "}" , "from" , module_path ;
module_path          = string_literal ;
function_declaration = [ "export" ] , "function" , identifier , "(" , ")" , "{" , { statement } , "}" ;
statement            = log_call | function_call ;
log_call             = "console" , "." , "log" , "(" , string_literal , ")" ;
function_call        = identifier , "(" , ")" ;
entry_call           = function_call ;
```

The file given to the compiler is parsed as an `entry_module` and every file it imports, directly or through other imports, is parsed as an `imported_module`. A statement that starts with `console` followed by `.` is a `log_call`; any other statement is a `function_call`.

Every program that the first version of jsn accepted is still an `entry_module` and means the same thing.

## Tokens

```ebnf
identifier     = identifier_start , { identifier_start | digit } ;
identifier_start = letter | "_" | "$" ;
letter         = "A" | ... | "Z" | "a" | ... | "z" ;
digit          = "0" | ... | "9" ;
string_literal = '"' , { string_character } , '"' ;
string_character = ? any byte except '"', "\" and a line feed ? ;
punctuator     = "(" | ")" | "{" | "}" | "." | "," ;
whitespace     = " " | ? tab ? | ? carriage return ? | ? line feed ? ;
```

The identifiers `function`, `import` and `export` are keywords. Whitespace separates tokens and the tokenizer skips it. Statements and declarations follow one another with or without whitespace between them.

## Modules

- A module path names another file relative to the directory of the module that imports it. It starts with `./` or `../` and ends with `.js`, for example `"./greetings.js"` or `"../greetings.js"`. The compiler reports an error for any other path.
- Each file is loaded once, however many modules import it and by whatever path. Two paths name the same file when they are the same after resolving their `.` and `..` segments.
- Modules may import each other in a cycle. Only calls run, so a cycle of imports is fine.
- An import can go anywhere at the top level of a module, but not inside a function. Where it stands makes no difference: every name it imports can be called from anywhere in the module, including from functions above it and from the entry call.
- The compiler reports an error when an imported file cannot be read. The error points at the module path in the first import of that file in load order.
- Only the entry module ends with a call. An imported module that has a call outside a function is a syntax error.
- A file can be any size. The compiler reads each file as a stream and never holds a whole file in memory.
- The executable has a limit of 2 GiB on x86_64, because its calls and jumps are 32-bit, and of 128 MiB on aarch64, because its calls and jumps reach 128 MiB. The compiler reports an error at the statement that would take the executable past it, or at the name of the function whose return at its end would.
- The load order of the modules is the entry module first, then breadth first through the imports, in the order each module declares them, with each file in it once. The compiler loads files in parallel and they finish in any order, but the executable and the errors follow the load order, so the same files always give the same executable and the same error.

## Names

- Each module has its own set of names: the functions it declares and the names it imports. A name appears once in that set. The compiler reports an error when two functions, two imported names, or a function and an imported name in the same module share a name.
- Every call, the entry call included, names a function in its own module's set of names. The compiler reports an error when it names anything else.
- Every imported name is a function that the imported module declares with `export`. The compiler reports an error when the imported module has no such function, or has it without `export`. A module cannot export a name that it imports.
- A function can call itself, directly or through other functions, in the same module or across modules.

## Meaning

- Running the program runs the entry call.
- A call runs the body of the function it names, then carries on with the statement after the call.
- Every call that has not finished yet takes space on the stack. The language has no conditions yet, so a function that calls itself never finishes, and the program runs until the stack runs out. The operating system then ends it: Linux and macOS with the signal `SIGSEGV`, which a shell reports as exit code 139, and Windows with the exception code `STATUS_STACK_OVERFLOW` (`0xC00000FD`). Everything it wrote before that has already gone to standard output. How many calls fit depends on the stack size limit, which `ulimit -s` shows on Linux and macOS. On Windows the executable reserves 1 MiB of stack.
- Each `log_call` writes its string, then a line feed, to standard output.
- The program exits with code 0 when every write succeeds. It exits with code 1 as soon as a write fails or writes fewer bytes than asked.

## Errors

Every error is printed as `<file>:<line>:<column>: <message>`, where `<file>` is the path of the module the error is in, relative to the directory the compiler runs in, with its `.` and `..` segments resolved. The first error stops the compile. When more than one module has an error, the compiler reports the error of the module that comes first in load order, and within that module the error that comes first in the file.
