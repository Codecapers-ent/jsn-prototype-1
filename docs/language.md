# The jsn language

jsn parses JavaScript and compiles a part of it. A program is one or more files, called modules. The parser reads every module with the whole grammar of an ECMAScript 2025 module. The compiler compiles modules that declare functions that print lines with `console.log` and call other functions, and that import functions other modules export. The file given to the compiler is the entry module, and it ends with one call that starts the program.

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

## Two grammars

jsn reads each module with two grammars, one inside the other:

- **The parser's grammar** is the whole of JavaScript, as ECMAScript 2025 defines it for a module. The parser accepts every module that a JavaScript engine accepts as an ECMAScript 2025 module, builds its syntax tree and reports a syntax error for the rest. [The parser's grammar](#the-parsers-grammar) gives it.
- **The compiled grammar** is the part of JavaScript that jsn compiles to machine code: imports of functions, functions that print lines and call other functions, and the call that starts the program. [The compiled grammar](#the-compiled-grammar) gives it. When a module keeps to the parser's grammar but uses a statement, declaration or expression outside the compiled grammar, the compiler reports an error at it.

`jsn --parse <source.js>` runs only the parser on one file and prints its syntax tree. [Printing the syntax tree](#printing-the-syntax-tree) describes the output.

## The parser's grammar

The grammar is in EBNF (ISO 14977). Text in double quotes is a terminal: a punctuator, a keyword, or a contextual keyword such as `async`, `of`, `get` or `from`, which is an identifier everywhere else. A rule that ends in `_list` repeats what it names, separated by commas. Comments in `(*` and `*)` state the conditions the parser checks that EBNF cannot show. The names follow the rules of the ECMAScript specification, so each one can be looked up there.

### Modules and statements

```ebnf
module                    = { module_item } ;
module_item               = import_declaration | export_declaration | statement_list_item ;
statement_list_item       = statement | declaration ;
declaration               = function_declaration | class_declaration | lexical_declaration ;

statement                 = block_statement | variable_statement | empty_statement
                          | expression_statement | if_statement | do_while_statement
                          | while_statement | for_statement | for_in_statement | for_of_statement
                          | continue_statement | break_statement | return_statement
                          | switch_statement | labeled_statement | throw_statement
                          | try_statement | debugger_statement ;

block_statement           = "{" , { statement_list_item } , "}" ;
variable_statement        = "var" , variable_declaration_list , ";" ;
lexical_declaration       = ( "let" | "const" ) , variable_declaration_list , ";" ;
variable_declaration_list = variable_declaration , { "," , variable_declaration } ;
variable_declaration      = binding_target , [ "=" , assignment_expression ] ;
                            (* A const declaration and a pattern need the initializer,
                               except as the binding of a for-in or for-of statement. *)
empty_statement           = ";" ;
expression_statement      = expression , ";" ;
                            (* It cannot start with "{", "function", "class", "let [" or
                               "async function" with no line terminator in between. *)
if_statement              = "if" , "(" , expression , ")" , statement , [ "else" , statement ] ;
do_while_statement        = "do" , statement , "while" , "(" , expression , ")" , [ ";" ] ;
while_statement           = "while" , "(" , expression , ")" , statement ;
for_statement             = "for" , "(" , [ for_initializer ] , ";" , [ expression ] , ";" ,
                            [ expression ] , ")" , statement ;
for_initializer           = ( "var" | "let" | "const" ) , variable_declaration_list
                          | expression ;
                            (* The initializer has no "in" operator outside parentheses. *)
for_in_statement          = "for" , "(" , for_binding , "in" , expression , ")" , statement ;
for_of_statement          = "for" , [ "await" ] , "(" , for_binding , "of" ,
                            assignment_expression , ")" , statement ;
for_binding               = ( "var" | "let" | "const" ) , binding_target
                          | left_hand_side_expression ;
continue_statement        = "continue" , [ identifier ] , ";" ;
break_statement           = "break" , [ identifier ] , ";" ;
return_statement          = "return" , [ expression ] , ";" ;
switch_statement          = "switch" , "(" , expression , ")" , "{" , { switch_case } , "}" ;
switch_case               = ( "case" , expression | "default" ) , ":" , { statement_list_item } ;
labeled_statement         = identifier , ":" , statement ;
throw_statement           = "throw" , expression , ";" ;
try_statement             = "try" , block_statement ,
                            ( catch_clause , [ finally_clause ] | finally_clause ) ;
catch_clause              = "catch" , [ "(" , binding_target , ")" ] , block_statement ;
finally_clause            = "finally" , block_statement ;
debugger_statement        = "debugger" , ";" ;
```

### Functions and classes

```ebnf
function_declaration      = [ "async" ] , "function" , [ "*" ] , identifier ,
                            parameters , function_body ;
function_expression       = [ "async" ] , "function" , [ "*" ] , [ identifier ] ,
                            parameters , function_body ;
parameters                = "(" , [ parameter , { "," , parameter } , [ "," ] ] , ")" ;
parameter                 = binding_target , [ "=" , assignment_expression ]
                          | "..." , binding_target ;
                            (* A rest parameter comes last, with no comma after it. *)
function_body             = "{" , { statement_list_item } , "}" ;
arrow_function            = [ "async" ] , ( identifier | parameters ) , "=>" ,
                            ( function_body | assignment_expression ) ;
                            (* No line terminator comes before "=>", or between "async"
                               and what follows it. *)

class_declaration         = "class" , identifier , class_tail ;
class_expression          = "class" , [ identifier ] , class_tail ;
class_tail                = [ "extends" , left_hand_side_expression ] ,
                            "{" , { class_element } , "}" ;
class_element             = [ "static" ] , method_definition
                          | [ "static" ] , class_element_name , [ "=" , assignment_expression ] , ";"
                          | "static" , block_statement
                          | ";" ;
method_definition         = [ "async" ] , [ "*" ] , class_element_name , parameters , function_body
                          | "get" , class_element_name , "(" , ")" , function_body
                          | "set" , class_element_name , "(" , parameter , ")" , function_body ;
class_element_name        = property_name | private_name ;
property_name             = identifier_name | string_literal | numeric_literal
                          | "[" , assignment_expression , "]" ;
```

### Imports and exports

```ebnf
import_declaration        = "import" , ( import_clause , "from" , module_specifier
                                       | module_specifier ) ,
                            [ import_attributes ] , ";" ;
import_clause             = identifier , [ "," , ( namespace_import | named_imports ) ]
                          | namespace_import
                          | named_imports ;
namespace_import          = "*" , "as" , identifier ;
named_imports             = "{" , [ import_specifier , { "," , import_specifier } , [ "," ] ] , "}" ;
import_specifier          = identifier | module_export_name , "as" , identifier ;
module_specifier          = string_literal ;
import_attributes         = "with" , "{" , [ import_attribute , { "," , import_attribute } ,
                            [ "," ] ] , "}" ;
import_attribute          = ( identifier_name | string_literal ) , ":" , string_literal ;

export_declaration        = "export" , "*" , [ "as" , module_export_name ] , "from" ,
                            module_specifier , [ import_attributes ] , ";"
                          | "export" , named_exports , [ "from" , module_specifier ,
                            [ import_attributes ] ] , ";"
                          | "export" , ( variable_statement | declaration )
                          | "export" , "default" , ( function_expression | class_expression ) 
                          | "export" , "default" , assignment_expression , ";" ;
                            (* After "default", a function or class starts a declaration whose
                               name can be left out, and any other expression cannot start with
                               "function", "class" or "async function". *)
named_exports             = "{" , [ export_specifier , { "," , export_specifier } , [ "," ] ] , "}" ;
export_specifier          = module_export_name , [ "as" , module_export_name ] ;
module_export_name        = identifier_name | string_literal ;
```

### Expressions

```ebnf
expression                = assignment_expression , { "," , assignment_expression } ;
assignment_expression     = conditional_expression
                          | arrow_function
                          | yield_expression
                          | assignment_target , assignment_operator , assignment_expression ;
assignment_operator       = "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "**=" | "<<=" | ">>="
                          | ">>>=" | "&=" | "|=" | "^=" | "&&=" | "||=" | "??=" ;
yield_expression          = "yield" , [ [ "*" ] , assignment_expression ] ;
                            (* No line terminator comes between "yield" and its argument. *)
conditional_expression    = binary_expression , [ "?" , assignment_expression , ":" ,
                            assignment_expression ] ;
binary_expression         = unary_expression , { binary_operator , unary_expression } ;
                            (* The operators group by the precedence table below. *)
binary_operator           = "??" | "||" | "&&" | "|" | "^" | "&" | "==" | "!=" | "===" | "!=="
                          | "<" | ">" | "<=" | ">=" | "instanceof" | "in" | "<<" | ">>" | ">>>"
                          | "+" | "-" | "*" | "/" | "%" | "**" ;
unary_expression          = update_expression
                          | ( "delete" | "void" | "typeof" | "+" | "-" | "~" | "!" | "await" ) ,
                            unary_expression ;
update_expression         = left_hand_side_expression , [ "++" | "--" ]
                          | ( "++" | "--" ) , unary_expression ;
                            (* No line terminator comes before a postfix "++" or "--". *)
left_hand_side_expression = { "new" } , member_expression , { call_part } ;
                            (* Each "new" takes the arguments right after its member
                               expression, or none. *)
member_expression         = ( primary_expression | "super" , property_part
                          | "new" , "." , "target" | "import" , "." , "meta"
                          | "import" , "(" , assignment_expression ,
                            [ "," , [ assignment_expression , [ "," ] ] ] , ")" ) ,
                            { property_part | template_literal } ;
call_part                 = arguments | property_part | template_literal
                          | "?." , ( arguments | "[" , expression , "]" | identifier_name
                          | private_name ) ;
property_part             = "." , ( identifier_name | private_name ) | "[" , expression , "]" ;
arguments                 = "(" , [ argument , { "," , argument } , [ "," ] ] , ")" ;
argument                  = [ "..." ] , assignment_expression ;
                            (* "super" also starts a call, "super" , arguments, in the
                               constructor of a class with "extends". *)

primary_expression        = "this" | identifier | literal | array_literal | object_literal
                          | function_expression | class_expression | arrow_function
                          | regular_expression_literal | template_literal
                          | "(" , expression , ")" ;
literal                   = "null" | "true" | "false" | numeric_literal | string_literal ;
array_literal             = "[" , { [ [ "..." ] , assignment_expression ] , "," } ,
                            [ [ "..." ] , assignment_expression ] , "]" ;
object_literal            = "{" , [ property_definition , { "," , property_definition } ,
                            [ "," ] ] , "}" ;
property_definition       = identifier
                          | property_name , ":" , assignment_expression
                          | method_definition
                          | "..." , assignment_expression ;
template_literal          = template_full
                          | template_head , expression , { template_middle , expression } ,
                            template_tail ;
```

### Patterns

A pattern takes a value apart into names. A binding pattern declares names, in a declaration, a parameter or a catch clause. An assignment pattern assigns to existing targets, on the left of `=` or in a for-in or for-of binding.

```ebnf
binding_target            = identifier | binding_pattern ;
binding_pattern           = "{" , [ binding_property , { "," , binding_property } , [ "," ] ] ,
                            [ "..." , identifier ] , "}"
                          | "[" , { [ binding_element ] , "," } , [ binding_element ] ,
                            [ "..." , binding_target ] , "]" ;
binding_property          = identifier , [ "=" , assignment_expression ]
                          | property_name , ":" , binding_element ;
binding_element           = binding_target , [ "=" , assignment_expression ] ;

assignment_target         = identifier | member_expression | assignment_pattern ;
                            (* A compound operator such as "+=" takes only an identifier or a
                               member expression. *)
assignment_pattern        = "{" , [ assignment_property , { "," , assignment_property } ,
                            [ "," ] ] , [ "..." , assignment_target ] , "}"
                          | "[" , { [ assignment_element ] , "," } , [ assignment_element ] ,
                            [ "..." , assignment_target ] , "]" ;
assignment_property       = identifier , [ "=" , assignment_expression ]
                          | property_name , ":" , assignment_element ;
assignment_element        = assignment_target , [ "=" , assignment_expression ] ;
```

The parser reads an array or object literal, or a parenthesized list, as an expression first, because it cannot tell a pattern until it reaches the `=` or the `=>` after it. It then turns the expression into the pattern the specification calls its cover grammar, and reports an error when the expression has a part a pattern cannot have.

### Precedence

The binary operators group from the loosest to the tightest:

| Precedence | Operators | Grouping |
| --- | --- | --- |
| Loosest | `??` | Left to right. It cannot mix with `\|\|` or `&&` without parentheses. |
| | `\|\|` | Left to right. |
| | `&&` | Left to right. |
| | `\|` | Left to right. |
| | `^` | Left to right. |
| | `&` | Left to right. |
| | `==` `!=` `===` `!==` | Left to right. |
| | `<` `>` `<=` `>=` `instanceof` `in` | Left to right. |
| | `<<` `>>` `>>>` | Left to right. |
| | `+` `-` | Left to right. |
| | `*` `/` `%` | Left to right. |
| Tightest | `**` | Right to left. Its left operand cannot be a unary expression without parentheses. |

Every binary operator binds tighter than `?` `:`, which binds tighter than assignment, `yield` and arrow functions, which bind tighter than `,`. Unary operators bind tighter than every binary operator, update operators tighter still, and calls, member access and `new` tightest of all.

### Contexts

Some rules depend on where the parser is:

- **Strict mode.** A module is always strict mode code. So `with` statements, legacy octal literals such as `010`, octal escapes such as `"\1"`, and `delete` of a name are syntax errors. The reserved words of strict mode (`implements`, `interface`, `let`, `package`, `private`, `protected`, `public`, `static` and `yield`) cannot be names, and `eval` and `arguments` cannot be declared or assigned to.
- **`await`.** `await` is a reserved word in a module. An `await` expression can stand at the top level of the module and in an async function, outside its parameters. `for await` follows the same rule.
- **`yield`.** A `yield` expression can stand in a generator function, outside its parameters.
- **`return`.** A `return` statement can stand only in a function.
- **`break` and `continue`.** `break` with no label can stand only in a loop or a `switch`, and `continue` only in a loop. A label names a statement around it in the same function, and `continue` with a label needs a label on a loop. A label cannot be used twice around the same statement.
- **`super`.** `super.name` and `super[name]` can stand in methods and in class fields and static blocks. `super(...)` can stand only in the constructor of a class with `extends`. Arrow functions take the rules of the function around them.
- **`new.target`.** It can stand in any function that is not an arrow function, in class fields and static blocks, and in arrow functions inside those.
- **Class fields and static blocks.** `arguments` cannot be named there, and `await` cannot be used as a name or an expression in a static block.
- **Declarations as single statements.** The body of an `if`, a loop or a label is a statement, not a declaration, so `if (a) let b = 1` and `if (a) function f() {}` are syntax errors.

### Checks on functions, classes and literals

The parser also reports these errors:

- A function's parameters declare a name twice, or a function with a pattern, a default or a rest parameter has a body that starts with `"use strict"`.
- A getter has parameters, or a setter has other than one parameter, or a rest parameter.
- A class has two constructors, or its constructor is a getter, a setter, a generator or async. A class element is named `#constructor`, or a static one is named `prototype`.
- An optional chain is the target of an assignment or of `new`, or is followed by a template literal.
- A template literal has an invalid escape and no tag. A tagged template may hold one, and its cooked value is then missing.
- A regular expression literal has a flag outside `dgimsuyv`, the same flag twice, or both `u` and `v`.

### Automatic semicolon insertion

A statement that ends with `;` in the grammar may leave it out when the next token is on a later line, the next token is `}`, or the file ends, as the specification's rules for automatic semicolon insertion say. A `do`-`while` statement may also leave it out before any token. A line terminator after `return`, `break`, `continue` or `throw`, before a postfix `++` or `--`, before `=>`, after `yield` or after `async` ends the statement or expression there. A line terminator never ends the statement before a `(`, `[`, template literal or binary operator that continues it.

### Tokens

The tokenizer reads the source as UTF-8 and splits it into these tokens:

| Token | What it is |
| --- | --- |
| Identifier name | A name such as `greet`, `$value` or `_private`: an ASCII letter, `$`, `_` or a character outside ASCII, then any of those or digits. A `\u` escape stands for one character of the name. An identifier name that spells a reserved word is that keyword, unless it has an escape in it, which makes it neither a keyword nor a name. |
| Private name | `#` and an identifier name, such as `#count`, naming a private class element. |
| Numeric literal | A decimal number such as `42`, `3.14`, `.5` or `6.02e23`, or a whole number in hexadecimal (`0x1F`), octal (`0o17`) or binary (`0b101`). An `_` can stand between two digits. A whole number ending in `n` is a BigInt literal, such as `10n`. An identifier or digit cannot follow a numeric literal directly. |
| String literal | Text between `"` or `'` quotes on one line. The escapes are `\b`, `\f`, `\n`, `\r`, `\t`, `\v`, `\0`, `\x` with two hex digits, `\u` with four hex digits or with hex digits in braces up to `10FFFF`, a backslash before a line terminator, which continues the string on the next line, and a backslash before any other character, which stands for that character. |
| Template | Text between backticks, which can span lines and holds `${` expression `}` substitutions. Its tokens are a whole template with no substitution, the head up to the first `${`, the middles between substitutions and the tail after the last one. |
| Regular expression literal | `/`, the pattern, `/` and flags, such as `/ab+c/gi`, where an expression can start. Elsewhere `/` is division. The pattern runs to the first `/` outside a character class `[...]` and after no backslash, and stays on one line. |
| Punctuator | `{ } ( ) [ ] . ... ; , < > <= >= == != === !== + - * % ** ++ -- << >> >>> & \| ^ ! ~ && \|\| ?? ? ?. : = += -= *= %= **= <<= >>= >>>= &= \|= ^= &&= \|\|= ??= => / /=` |

Between tokens, the tokenizer skips whitespace and comments. Whitespace is space, tab, vertical tab, form feed, no-break space, the byte order mark and every other Unicode space separator. A line terminator is a line feed, a carriage return, a carriage return and line feed together, U+2028 or U+2029. A comment is `//` to the end of the line, or `/*` to the next `*/`, which can span lines. A file can also start with `#!` and a line that the tokenizer skips, as a script that runs with a shebang line does.

Lines are counted from 1 at each line terminator, and columns are counted in bytes from 1, so an error points at the byte where the problem starts.

## The compiled grammar

The compiler builds an executable from the syntax trees of the entry module and every module it imports. Every item at the top level of each module, and every statement in each function, must keep to this grammar, which is a part of the parser's grammar:

```ebnf
entry_module         = { module_item } , entry_call , { import_declaration | ";" } ;
imported_module      = { module_item } ;
module_item          = import_declaration | function_declaration | ";" ;
import_declaration   = "import" , "{" , identifier , { "," , identifier } , [ "," ] , "}" ,
                       "from" , module_path , [ ";" ] ;
module_path          = string_literal ;
function_declaration = [ "export" ] , "function" , identifier , "(" , ")" ,
                       "{" , { statement } , "}" ;
statement            = log_call | function_call | ";" ;
log_call             = "console" , "." , "log" , "(" , string_literal , ")" , [ ";" ] ;
function_call        = identifier , "(" , ")" , [ ";" ] ;
entry_call           = function_call ;
```

`console` and `log` are the identifiers with that text. The tokens, comments, line terminators and automatic semicolon insertion are those of the parser's grammar, so a statement that leaves out its `;` ends at a line terminator. A string literal can hold any of the escapes in [Tokens](#tokens). The compiler writes its value as UTF-8, and a `\u` escape that stands for half of a UTF-16 surrogate pair with no other half gives the three bytes that WTF-8 writes for it.

The entry module is parsed as an `entry_module` and every module it imports, directly or through other imports, as an `imported_module`. When a module has an item outside its rule, the compiler reports `jsn compiles only imports, functions and the call that starts the program here.` at that item, or a message that names the part of the item outside the rule, such as an import with a default name or a function with parameters.

Every program that an earlier version of jsn compiled is still an `entry_module` and means the same thing, as long as each statement starts on its own line, which every example does.

## Printing the syntax tree

`jsn --parse <source.js>` reads only that one file, with the parser's grammar, and prints its syntax tree to standard output. It exits with code 0 when the file keeps to the grammar, and with code 1, after printing the error as `<file>:<line>:<column>: <message>` on standard error, when it does not or cannot be read. The tree of every item before the error is already printed by then, because the parser prints each top-level item as soon as it has read it.

The tree has the node types and fields of [ESTree](https://github.com/estree/estree), the format JavaScript tools such as acorn and ESLint share, so a tree can be checked against theirs. Each node takes one line, indented two spaces deeper than its parent:

```
Program
  body:
    ExpressionStatement
      expression: CallExpression
        callee: MemberExpression
          object: Identifier console
          property: Identifier log
        arguments:
          Literal "Hello, world!"
```

- A line starts with the name of the field the node is in and a colon, then the node type, then the node's flags and values.
- A field that holds a list of nodes takes a line of its own, `arguments:`, and each node in the list follows on its own line, one level deeper. An empty list and a missing node take no line. A hole in an array, such as the middle of `[a, , b]`, is the line `null`.
- `Identifier` and `PrivateIdentifier` are followed by the name, without the `#`. `Literal` is followed by its value: a string in double quotes with the escapes JSON uses, a number or BigInt as the source writes it, `true`, `false`, `null`, or a regular expression as the source writes it.
- A flag is a word that is there when the flag is set: `async`, `generator`, `expression`, `computed`, `optional`, `static`, `shorthand`, `method`, `prefix`, `delegate`, `await` and `tail`. A value is a name, `=` and the value: `operator=+`, `kind=let` or `kind=get`.
- A `TemplateElement` has `cooked=` and `raw=`, each a string in double quotes, and has no `cooked=` when its escape is invalid in a tagged template.
- A parenthesized expression prints as the expression inside the parentheses. A string at the start of a body, such as `"use strict"`, is an `ExpressionStatement` like any other.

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
