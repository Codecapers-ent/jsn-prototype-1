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

## Grammar

The grammar is in EBNF (ISO 14977). Text in double quotes is a terminal. `console`, `log` and `from` are identifiers whose text the parser checks.

```ebnf
entry_module         = { import_declaration } , { function_declaration } , entry_call ;
imported_module      = { import_declaration } , { function_declaration } ;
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
- The compiler reports an error when an imported file cannot be read. The error points at the module path in the import.
- Only the entry module ends with a call. An imported module that has a call outside a function is a syntax error.
- Every file has the 1 MiB size limit that the entry file has.

## Names

- Each module has its own set of names: the functions it declares and the names it imports. A name appears once in that set. The compiler reports an error when two functions, two imported names, or a function and an imported name in the same module share a name.
- Every call, the entry call included, names a function in its own module's set of names. The compiler reports an error when it names anything else.
- Every imported name is a function that the imported module declares with `export`. The compiler reports an error when the imported module has no such function, or has it without `export`. A module cannot export a name that it imports.
- Calls must not form a cycle, because with no conditions a function that calls itself, directly or through other functions, never ends. The compiler reports an error at a call that closes a cycle. This holds for every function in every module, whether the program calls it or not.

## Meaning

- Running the program runs the entry call.
- A call runs the body of the function it names, then carries on with the statement after the call.
- Each `log_call` writes its string, then a line feed, to standard output.
- The program exits with code 0 when every write succeeds. It exits with code 1 as soon as a write fails or writes fewer bytes than asked.

## Errors

Every error is printed as `<file>:<line>:<column>: <message>`, where `<file>` is the path of the module the error is in. The first error stops the compile.
