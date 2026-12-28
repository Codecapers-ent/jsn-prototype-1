# The jsn language

jsn compiles the whole of JavaScript as ECMAScript 2025 defines it for a module. A program is one or more files, called modules. The file given to the compiler is the entry module, and the compiler compiles it and every module it imports, directly, through other imports or through `import()` with a string literal. Every statement, expression, declaration and built-in of ECMAScript 2025 compiles to machine code, and the program behaves as it does in Node v26, the reference for console output and the order of jobs and timers.

The smallest program is `examples/hello.js`:

```js
function main() {
  console.log("Hello, world!")
}

main()
```

A program can use any part of the language, in one module or across many. This excerpt of `examples/modules/live-bindings/live-bindings.js` imports bindings from another module in several forms and prints them after the other module changes them:

```js
import snapshot, { count, current, increment, reset } from "./lib/counter.js"
import * as counter from "./lib/counter.js"
// ...rest of the imports unchanged...

function printCount(label) {
  const views = [count, current, countByString, counter.count, forwardedCount, snapshot]
  console.log(`${label}: ${views.join(" ")}`)
}

printCount("at the start")
increment()
increment()
printCount("after two increments")
```

The folders of `examples/` hold a program for each area of the language and the built-ins, and a smoke test checks each one against Node v26, live. [testing.md](testing.md) lists the folders.

## The grammar

The parser reads every module with the whole grammar of an ECMAScript 2025 module. It accepts every module that a JavaScript engine accepts as an ECMAScript 2025 module and reports a syntax error, with its early errors, for the rest. [The parser's grammar](#the-parsers-grammar) gives the grammar, and the compiler compiles every module that keeps to it. It also reads `using` and `await using` declarations, from ECMAScript 2026's explicit resource management, which [using-declarations.md](using-declarations.md) explains.

A module whose file ends in `.ts`, `.mts`, `.cts` or `.tsx` is TypeScript, and the compiler reads it with the TypeScript parser and the grammar in [The TypeScript grammar](#the-typescript-grammar).

`jsn --parse <source.js>` runs only the parser on one file and prints its syntax tree. [Printing the syntax tree](#printing-the-syntax-tree) describes the output.

## The parser's grammar

The grammar is in EBNF (ISO 14977). Text in double quotes is a terminal: a punctuator, a keyword, or a contextual keyword such as `async`, `of`, `get` or `from`, which is an identifier everywhere else. A rule that ends in `_list` repeats what it names, separated by commas. Comments in `(*` and `*)` state the conditions the parser checks that EBNF cannot show. The names follow the rules of the ECMAScript specification, so each one can be looked up there.

### Modules and statements

```ebnf
module                    = { module_item } ;
module_item               = import_declaration | export_declaration | statement_list_item ;
statement_list_item       = statement | declaration ;
declaration               = function_declaration | class_declaration | lexical_declaration
                          | using_declaration | await_using_declaration ;

statement                 = block_statement | variable_statement | empty_statement
                          | expression_statement | if_statement | do_while_statement
                          | while_statement | for_statement | for_in_statement | for_of_statement
                          | continue_statement | break_statement | return_statement
                          | switch_statement | labeled_statement | throw_statement
                          | try_statement | debugger_statement | with_statement ;

block_statement           = "{" , { statement_list_item } , "}" ;
variable_statement        = "var" , variable_declaration_list , ";" ;
lexical_declaration       = ( "let" | "const" ) , variable_declaration_list , ";" ;
variable_declaration_list = variable_declaration , { "," , variable_declaration } ;
variable_declaration      = binding_target , [ "=" , assignment_expression ] ;
                            (* A const declaration and a pattern need the initializer,
                               except as the binding of a for-in or for-of statement. *)
using_declaration         = "using" , using_binding_list , ";" ;
                            (* No line terminator after "using", and the next token is an
                               identifier. Not directly in a case or default clause. *)
await_using_declaration   = "await" , "using" , using_binding_list , ";" ;
                            (* Only where "await" is an operator, with no line terminator
                               after "await" or "using". Not directly in a case clause. *)
using_binding_list        = using_binding , { "," , using_binding } ;
using_binding             = binding_identifier , "=" , assignment_expression ;
                            (* jsn does not read a using declaration in the head of a for,
                               for-in or for-of statement yet. *)
empty_statement           = ";" ;
expression_statement      = expression , ";" ;
                            (* It cannot start with "{", "function", "class", "let [" or
                               "async function" with no line terminator in between. *)
if_statement              = "if" , "(" , expression , ")" , statement , [ "else" , statement ] ;
do_while_statement        = "do" , statement , "while" , "(" , expression , ")" , [ ";" ] ;
while_statement           = "while" , "(" , expression , ")" , statement ;
(* Non-strict code only; strict-mode.md explains how a with statement's body looks names up. *)
with_statement            = "with" , "(" , expression , ")" , statement ;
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
                                       | "source" , identifier , "from" , module_specifier
                                       | module_specifier ) ,
                            [ import_attributes ] , ";" ;
                            (* The second form is a source phase import. "source" followed by
                               "from" and a module specifier is an ordinary default import of
                               the name "source". *)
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
                            [ "," , [ assignment_expression , [ "," ] ] ] , ")"
                          | "import" , "." , "source" , "(" , assignment_expression , ")" ) ,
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

## The TypeScript grammar

The compiler reads a module whose file ends in `.ts`, `.mts`, `.cts` or `.tsx` with the TypeScript parser, `ts-parser.zig`, and every other module with the JavaScript parser. TypeScript is JavaScript with types: its grammar is the grammar in [The parser's grammar](#the-parsers-grammar) with rules added for types, declarations of types, namespaces, enums and decorators, and with some of its rules changed to take them. TypeScript erases every type, so a module that uses only types runs as the JavaScript left once they are gone.

The grammar below is in the same EBNF and uses the same names. It gives each rule TypeScript adds, and each JavaScript rule it changes in full, in place of the rule of the same name above. Every other rule is as in [The parser's grammar](#the-parsers-grammar). [The full TypeScript grammar](#the-full-typescript-grammar) is the grammar the TypeScript parser grows towards. [The TypeScript parser's grammar](#the-typescript-parsers-grammar) is the part of it the parser reads today, and grows with each TypeScript feature jsn compiles.

### The full TypeScript grammar

TypeScript's last language specification is the one for TypeScript 1.8, whose grammar is in its appendix A. Every later release added syntax with no new specification, so this grammar takes the 1.8 grammar and adds what TypeScript 6.0's own parser, `src/compiler/parser.ts` in microsoft/TypeScript, reads beyond it: conditional, mapped, template literal and indexed access types, `unique symbol`, `keyof`, `infer`, labeled and optional tuple elements, type predicates with `asserts`, `satisfies`, `as const`, `accessor`, `override`, `const`, `in` and `out` type parameters, `import type`, instantiation expressions and the decorators of ECMAScript.

#### Types

```ebnf
type_annotation           = ":" , type ;
return_type_annotation    = ":" , return_type ;
return_type               = type_predicate | type ;
type_predicate            = "asserts" , ( identifier | "this" ) , [ "is" , type ]
                          | ( identifier | "this" ) , "is" , type ;

type                      = conditional_type | function_type | constructor_type ;
conditional_type          = union_type , [ "extends" , union_type , "?" , type , ":" , type ] ;
                            (* The type after "extends" is read with no conditional type at
                               its top, so "infer" there takes no constraint that reads as
                               one. *)
union_type                = [ "|" ] , intersection_type , { "|" , intersection_type } ;
intersection_type         = [ "&" ] , type_operator , { "&" , type_operator } ;
type_operator             = ( "keyof" | "unique" | "readonly" ) , type_operator
                          | "infer" , identifier , [ "extends" , type ]
                          | postfix_type ;
                            (* "unique" takes only "symbol", and "readonly" only an array or
                               tuple type. *)
postfix_type              = primary_type , { "[" , [ type ] , "]" } ;
                            (* "[" "]" is an array type and "[" type "]" an indexed access
                               type. No line terminator comes before the "[". *)
primary_type              = parenthesized_type | predefined_type | type_reference
                          | object_type | mapped_type | tuple_type | type_query | "this"
                          | literal_type | template_literal_type | import_type ;
parenthesized_type        = "(" , type , ")" ;
predefined_type           = "any" | "unknown" | "number" | "bigint" | "boolean" | "string"
                          | "symbol" | "object" | "never" | "void" | "undefined" | "null" ;
type_reference            = type_name , [ type_arguments ] ;
                            (* No line terminator comes before the "<" of the arguments. *)
type_name                 = identifier , { "." , identifier_name } ;
type_arguments            = "<" , type , { "," , type } , [ "," ] , ">" ;
literal_type              = [ "-" ] , numeric_literal | string_literal | "true" | "false" ;
                            (* A numeric literal here may be a BigInt literal. *)
template_literal_type     = template_full
                          | template_head , type , { template_middle , type } , template_tail ;
type_query                = "typeof" , ( type_name | import_type ) , [ type_arguments ] ;
import_type               = "import" , "(" , string_literal , [ "," , import_type_options ] ,
                            ")" , [ "." , type_name ] , [ type_arguments ] ;
import_type_options       = "{" , "with" , ":" , "{" , [ import_attribute ,
                            { "," , import_attribute } , [ "," ] ] , "}" , [ "," ] , "}" ;

function_type             = [ type_parameters ] , parameters , "=>" , return_type ;
constructor_type          = [ "abstract" ] , "new" , [ type_parameters ] , parameters , "=>" ,
                            return_type ;

object_type               = "{" , [ type_member , { ( ";" | "," ) , type_member } ,
                            [ ";" | "," ] ] , "}" ;
                            (* A line terminator also separates two members. *)
type_member               = property_signature | method_signature | call_signature
                          | construct_signature | index_signature | get_accessor_signature
                          | set_accessor_signature ;
property_signature        = [ "readonly" ] , property_name , [ "?" ] , [ type_annotation ] ;
method_signature          = property_name , [ "?" ] , call_signature ;
call_signature            = [ type_parameters ] , parameters , [ return_type_annotation ] ;
construct_signature       = "new" , call_signature ;
index_signature           = { modifier } , "[" , identifier , ":" , type , "]" ,
                            type_annotation ;
get_accessor_signature    = "get" , property_name , "(" , ")" , [ type_annotation ] ;
set_accessor_signature    = "set" , property_name , "(" , parameter , ")" ;
mapped_type               = "{" , [ [ "+" | "-" ] , "readonly" ] , "[" , identifier , "in" ,
                            type , [ "as" , type ] , "]" , [ [ "+" | "-" ] , "?" ] ,
                            [ type_annotation ] , [ ";" | "," ] , "}" ;
tuple_type                = "[" , [ tuple_element , { "," , tuple_element } , [ "," ] ] , "]" ;
tuple_element             = [ "..." ] , identifier , [ "?" ] , ":" , type
                          | [ "..." ] , type , [ "?" ] ;
                            (* Either every element has a label or none has. *)

type_parameters           = "<" , type_parameter , { "," , type_parameter } , [ "," ] , ">" ;
type_parameter            = [ "const" ] , [ "in" ] , [ "out" ] , identifier ,
                            [ "extends" , type ] , [ "=" , type ] ;
```

#### Declarations

```ebnf
declaration               = function_declaration | class_declaration | lexical_declaration
                          | using_declaration | await_using_declaration
                          | type_alias_declaration | interface_declaration | enum_declaration
                          | namespace_declaration | ambient_declaration ;
type_alias_declaration    = "type" , identifier , [ type_parameters ] , "=" , type , ";" ;
interface_declaration     = "interface" , identifier , [ type_parameters ] ,
                            [ "extends" , type_reference , { "," , type_reference } ] ,
                            object_type ;
enum_declaration          = [ "const" ] , "enum" , identifier , "{" , [ enum_member ,
                            { "," , enum_member } , [ "," ] ] , "}" ;
enum_member               = ( identifier_name | string_literal ) , [ "=" ,
                            assignment_expression ] ;
namespace_declaration     = ( "namespace" | "module" ) , identifier , { "." , identifier } ,
                            namespace_body ;
namespace_body            = "{" , { module_item } , "}" ;
                            (* No line terminator comes between "namespace" or "module" and
                               the name. *)
ambient_declaration       = "declare" , ( variable_statement | lexical_declaration
                          | function_signature | class_declaration | enum_declaration
                          | namespace_declaration | type_alias_declaration
                          | interface_declaration | ambient_module_declaration
                          | global_augmentation ) ;
ambient_module_declaration = "module" , string_literal , ( namespace_body | ";" ) ;
global_augmentation       = "global" , namespace_body ;
function_signature        = [ "async" ] , "function" , [ "*" ] , identifier ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            ";" ;
                            (* An overload: a function declaration with no body, which
                               another with a body follows. Inside "declare" every function
                               has no body. *)
statement_list_item       = statement | declaration | function_signature ;
```

#### Functions and classes

These rules take the place of the rules of the same name in [Functions and classes](#functions-and-classes).

```ebnf
function_declaration      = [ "async" ] , "function" , [ "*" ] , identifier ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            function_body ;
function_expression       = [ "async" ] , "function" , [ "*" ] , [ identifier ] ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            function_body ;
parameters                = "(" , [ parameter , { "," , parameter } , [ "," ] ] , ")" ;
parameter                 = { decorator } , { parameter_modifier } , binding_target ,
                            [ "?" ] , [ type_annotation ] , [ "=" , assignment_expression ]
                          | { decorator } , "..." , binding_target , [ type_annotation ]
                          | "this" , type_annotation ;
                            (* A parameter modifier makes a parameter property, and stands
                               only in a constructor. A "this" parameter comes first. *)
parameter_modifier        = "public" | "private" | "protected" | "readonly" | "override" ;
arrow_function            = [ "async" ] , ( identifier | [ type_parameters ] , parameters ,
                            [ return_type_annotation ] ) , "=>" ,
                            ( function_body | assignment_expression ) ;

class_declaration         = { decorator } , [ "abstract" ] , "class" , identifier ,
                            [ type_parameters ] , class_tail ;
class_expression          = { decorator } , "class" , [ identifier ] , [ type_parameters ] ,
                            class_tail ;
class_tail                = [ "extends" , left_hand_side_expression , [ type_arguments ] ] ,
                            [ "implements" , type_reference , { "," , type_reference } ] ,
                            "{" , { class_element } , "}" ;
class_element             = { decorator } , { modifier } , method_definition
                          | { decorator } , { modifier } , class_element_name ,
                            [ "?" | "!" ] , [ type_annotation ] ,
                            [ "=" , assignment_expression ] , ";"
                          | { modifier } , class_element_name , [ "?" ] ,
                            call_signature , ";"
                          | index_signature , ";"
                          | "static" , block_statement
                          | ";" ;
                            (* The third form is a method overload, which a method with a
                               body follows. *)
modifier                  = "public" | "private" | "protected" | "static" | "readonly"
                          | "abstract" | "override" | "declare" | "accessor" ;
method_definition         = [ "async" ] , [ "*" ] , class_element_name , [ "?" ] ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            function_body
                          | "get" , class_element_name , "(" , ")" ,
                            [ type_annotation ] , function_body
                          | "set" , class_element_name , "(" , parameter , ")" ,
                            function_body ;
decorator                 = "@" , ( identifier , { "." , identifier_name } ,
                            [ type_arguments ] , [ arguments ]
                          | "(" , expression , ")" ) ;
```

#### Statements, imports and exports

These rules take the place of the rules of the same name in [Modules and statements](#modules-and-statements) and [Imports and exports](#imports-and-exports).

```ebnf
variable_declaration      = binding_target , [ "!" ] , [ type_annotation ] ,
                            [ "=" , assignment_expression ] ;
                            (* "!" is a definite assignment assertion, on a name with a type
                               and no initializer. *)
using_binding             = binding_identifier , [ type_annotation ] , "=" ,
                            assignment_expression ;
for_binding               = ( "var" | "let" | "const" | "using" | "await" , "using" ) ,
                            binding_target , [ type_annotation ]
                          | left_hand_side_expression ;
                            (* "using" and "await using" bind a name, in a for-of
                               statement only. *)
catch_clause              = "catch" , [ "(" , binding_target , [ type_annotation ] , ")" ] ,
                            block_statement ;
                            (* The type of a catch parameter is "any" or "unknown". *)

import_declaration        = "import" , [ "type" ] , import_clause , "from" , module_specifier ,
                            [ import_attributes ] , ";"
                          | "import" , "source" , identifier , "from" , module_specifier ,
                            [ import_attributes ] , ";"
                          | "import" , module_specifier , [ import_attributes ] , ";"
                          | [ "export" ] , "import" , [ "type" ] , identifier , "=" ,
                            ( type_name | "require" , "(" , string_literal , ")" ) , ";" ;
import_specifier          = [ "type" ] , ( identifier | module_export_name , "as" ,
                            identifier ) ;
export_declaration        = "export" , [ "type" ] , "*" , [ "as" , module_export_name ] ,
                            "from" , module_specifier , [ import_attributes ] , ";"
                          | "export" , [ "type" ] , named_exports , [ "from" ,
                            module_specifier , [ import_attributes ] ] , ";"
                          | "export" , ( variable_statement | declaration | function_signature )
                          | "export" , "default" , ( function_expression
                          | [ "abstract" ] , class_expression | interface_declaration )
                          | "export" , "default" , assignment_expression , ";"
                          | "export" , "=" , expression , ";"
                          | "export" , "as" , "namespace" , identifier , ";" ;
export_specifier          = [ "type" ] , module_export_name , [ "as" , module_export_name ] ;
```

#### Expressions

These rules take the place of the rules of the same name in [Expressions](#expressions). `as` and `satisfies` group with the relational operators in the [precedence table](#precedence), left to right, and take a type on their right.

```ebnf
binary_expression         = unary_expression , { binary_operator , unary_expression
                          | ( "as" | "satisfies" ) , ( type | "const" ) } ;
                            (* No line terminator comes before "as" or "satisfies". "const"
                               follows only "as". *)
unary_expression          = update_expression
                          | ( "delete" | "void" | "typeof" | "+" | "-" | "~" | "!" | "await" ) ,
                            unary_expression
                          | "<" , type , ">" , unary_expression ;
                            (* The last form is a type assertion, which a ".tsx" file does
                               not have, since there "<" starts an element. *)
left_hand_side_expression = { "new" } , member_expression , { call_part } ;
member_expression         = ( primary_expression | "super" , property_part
                          | "new" , "." , "target" | "import" , "." , "meta"
                          | "import" , "(" , assignment_expression ,
                            [ "," , [ assignment_expression , [ "," ] ] ] , ")"
                          | "import" , "." , "source" , "(" , assignment_expression , ")" ) ,
                            { property_part | template_literal | type_arguments | "!" } ;
                            (* Type arguments with no arguments after them make an
                               instantiation expression. "!" is a non-null assertion, with no
                               line terminator before it. *)
call_part                 = [ type_arguments ] , arguments | property_part | template_literal
                          | "!" | "?." , ( [ type_arguments ] , arguments
                          | "[" , expression , "]" | identifier_name | private_name ) ;
                            (* "<" starts type arguments only when what follows reads as
                               them up to the ">"; otherwise it is the less-than operator. *)
```

#### JSX

A `.tsx` file also has JSX elements as primary expressions.

```ebnf
primary_expression        = "this" | identifier | literal | array_literal | object_literal
                          | function_expression | class_expression | arrow_function
                          | regular_expression_literal | template_literal
                          | "(" , expression , ")" | jsx_element | jsx_fragment ;
jsx_element               = "<" , jsx_element_name , [ type_arguments ] ,
                            { jsx_attribute } , ( "/" , ">" | ">" , { jsx_child } , "<" , "/" ,
                            jsx_element_name , ">" ) ;
jsx_fragment              = "<" , ">" , { jsx_child } , "<" , "/" , ">" ;
jsx_element_name          = jsx_identifier , [ ":" , jsx_identifier ]
                          | jsx_identifier , { "." , identifier_name } ;
jsx_attribute             = jsx_identifier , [ ":" , jsx_identifier ] ,
                            [ "=" , ( string_literal | "{" , assignment_expression , "}"
                          | jsx_element | jsx_fragment ) ]
                          | "{" , "..." , assignment_expression , "}" ;
jsx_child                 = jsx_text | jsx_element | jsx_fragment
                          | "{" , [ [ "..." ] , assignment_expression ] , "}" ;
                            (* A JSX identifier may hold "-", and JSX text is any run of
                               characters but "{", "<", ">" and "}". *)
```

#### Contexts

- **Contextual keywords.** Every word that TypeScript adds, such as `type`, `interface`, `namespace`, `declare`, `abstract`, `readonly`, `keyof`, `infer`, `is`, `asserts`, `satisfies` and the names of the predefined types, is an identifier everywhere it does not start one of the rules above. So `let type = 1` and `type(1)` keep their JavaScript meaning.
- **Arrow functions and `<`.** `(a): b => c` and `<T>(a: T) => a` start an arrow function only when the tokens after them read as one, so the parser looks ahead to tell them from a conditional expression and from the less-than operator.
- **What runs.** Types, type aliases, interfaces, `declare`, overloads, `import type`, `export type`, type arguments, type assertions, `as`, `satisfies` and `!` are erased. Enums, namespaces with values, parameter properties, decorators, `import x = require(...)` and `export =` add code that runs.

### The TypeScript parser's grammar

The TypeScript parser reads [The parser's grammar](#the-parsers-grammar) with these rules added and changed, which give the part of [The full TypeScript grammar](#the-full-typescript-grammar) jsn compiles today. A rule here grows towards the rule of the same name in the full grammar as each TypeScript feature lands. The parser reads every type and adds no node for it, so the syntax tree holds the JavaScript that runs.

```ebnf
type_annotation           = ":" , type ;
return_type_annotation    = ":" , return_type ;
return_type               = "asserts" , ( identifier | "this" ) , [ "is" , type ]
                          | [ ( identifier | "this" ) , "is" ] , type ;
                            (* No line terminator comes before "is", or between "asserts"
                               and the name, which makes "asserts" alone a type name. *)

type                      = union_type , [ "extends" , type , "?" , type , ":" , type ] ;
                            (* A conditional type: no line terminator comes before
                               "extends", and the type after it is no conditional type unless
                               it is in brackets. *)
union_type                = [ "|" ] , intersection_type , { "|" , intersection_type } ;
intersection_type         = [ "&" ] , type_operator , { "&" , type_operator } ;
type_operator             = ( "keyof" | "readonly" | "unique" ) , type_operator
                          | infer_type | postfix_type ;
                            (* "keyof", "readonly" and "unique" are operators only when a
                               type follows them on their line, and names otherwise. *)
infer_type                = "infer" , identifier , [ "extends" , type ,
                            [ "?" , type , ":" , type ] ] ;
                            (* "infer" starts one only when a name follows it on its line.
                               The type after "extends" is no conditional type unless it is
                               in brackets. A "?" after it makes the infer type the checked
                               type of a conditional type, except where the infer type is
                               itself the type after an outer "extends", whose "?" it is. *)
postfix_type              = primary_type , { "[" , [ type ] , "]" } ;
                            (* No line terminator comes before the "[". *)
primary_type              = parenthesized_type | function_type | generic_function_type
                          | constructor_type | object_type | mapped_type | tuple_type
                          | literal_type | template_literal_type | type_query | import_type
                          | "void" | "null" | "this" | "true" | "false" | type_reference ;
literal_type              = string_literal | [ "-" ] , ( numeric_literal | bigint_literal ) ;
template_literal_type     = no_substitution_template
                          | template_head , type , { template_middle , type } ,
                            template_tail ;
type_reference            = type_name , [ type_arguments ] ;
                            (* No line terminator comes before the "<". *)
type_name                 = identifier , { "." , identifier_name } ;
                            (* The first name is no reserved word. *)
type_arguments            = "<" , type , { "," , type } , [ "," ] , ">" ;
                            (* The ">" may be the first character of ">>", ">>>", ">=",
                               ">>=" or ">>>=". *)
type_query                = "typeof" , identifier_name , { "." , identifier_name } ,
                            [ type_arguments ]
                          | "typeof" , import_type ;
import_type               = "import" , "(" , string_literal , [ "," , [ type , [ "," ] ] ] ,
                            ")" , { "." , identifier } , [ type_arguments ] ;
                            (* The second argument, the import attributes, reads as an
                               object type. The module is never loaded. *)
heritage_type_reference   = type_name , { "?." , identifier , { "." , identifier } } ,
                            [ type_arguments ] ;
                            (* TypeScript reads a heritage clause's reference as an
                               expression, so "?." may stand between its names; its checker
                               reports that, and its compiler erases the clause. *)
parenthesized_type        = "(" , type , ")" ;
function_type             = signature_parameters , "=>" , return_type ;
generic_function_type     = type_parameters , signature_parameters , "=>" , return_type ;
constructor_type          = [ "abstract" ] , "new" , [ type_parameters ] ,
                            signature_parameters , "=>" , return_type ;
                            (* "abstract" starts a constructor type only when "new" follows
                               it on its line. *)
signature_parameters      = "(" , [ signature_parameter , { "," , signature_parameter } ,
                            [ "," ] ] , ")" ;
signature_parameter       = { parameter_modifier } , [ "..." ] , type , [ "?" ] ,
                            [ type_annotation ] ;
parameter_modifier        = "public" | "private" | "protected" | "override" | "readonly" ;
                            (* Erased. "readonly" is a modifier only with a name after it
                               and then ":", ",", "?", "=" or ")"; otherwise it is the
                               readonly type operator. *)
                            (* A parameter's name, "this" and its patterns read as types,
                               so a parenthesized type is the signature parameters of one
                               type with no "=>" after them. *)
object_type               = "{" , { type_member , [ ";" | "," ] } , "}" ;
                            (* A member ends with ";", "," or a line terminator, and the
                               last needs none. *)
type_member               = call_signature | "new" , call_signature | index_signature
                          | ( "get" | "set" ) , property_name , call_signature
                          | [ "readonly" ] , property_name , [ "?" ] ,
                            ( call_signature | [ type_annotation ] ) ;
                            (* "get" and "set" start an accessor signature only when a name
                               or "[" follows them on their line, and are a member's name
                               otherwise. *)
property_name             = identifier_name | string_literal | numeric_literal
                          | "[" , ( type_name | string_literal | numeric_literal ) , "]" ;
                            (* A computed name, such as "[Symbol.iterator]". "[", a name
                               and ":" start an index signature instead. *)
mapped_type               = "{" , [ [ "+" | "-" ] , "readonly" ] , "[" , identifier , "in" ,
                            type , [ "as" , type ] , "]" , [ [ "+" | "-" ] , "?" ] ,
                            [ type_annotation ] , [ ";" | "," ] , "}" ;
                            (* "[", a name and "in" start a mapped type's member, which
                               stands alone in its braces. *)
call_signature            = [ type_parameters ] , signature_parameters ,
                            [ return_type_annotation ] ;
index_signature           = [ "readonly" ] , "[" , identifier , type_annotation , "]" ,
                            type_annotation ;
                            (* Also a class element, with "static" and "readonly" before it
                               and a ";" after it. *)
tuple_type                = "[" , [ tuple_element , { "," , tuple_element } , [ "," ] ] , "]" ;
tuple_element             = [ "..." ] , type , [ "?" ] , [ type_annotation ] ;
                            (* A label reads as a type, so "name: type" and "name?: type"
                               are an element with a label. *)

function_declaration      = [ "async" ] , "function" , [ "*" ] , identifier ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            function_body ;
function_expression       = [ "async" ] , "function" , [ "*" ] , [ identifier ] ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            function_body ;
function_signature        = [ "async" ] , "function" , [ "*" ] , identifier ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            ";" ;
                            (* An overload, which is erased. The ";" may be left out as
                               automatic semicolon insertion allows, but a "{" always starts
                               a body. *)
statement_list_item       = statement | declaration | function_signature ;
parameters                = "(" , [ "this" , [ type_annotation ] , [ "," ] ] ,
                            [ parameter , { "," , parameter } , [ "," ] ] , ")" ;
                            (* A "this" parameter is erased, so a function's length leaves
                               it out. Without a type, "this" is one only when "," or ")"
                               follows it. *)
parameter                 = { decorator } , binding_target , [ "?" ] , [ type_annotation ] ,
                            [ "=" , assignment_expression ]
                          | { decorator } , parameter_modifier , { parameter_modifier } ,
                            identifier , [ "?" ] , [ type_annotation ] ,
                            [ "=" , assignment_expression ]
                          | { decorator } , "..." , binding_target , [ type_annotation ] ;
                            (* A decorator before a parameter is TypeScript's experimental
                               kind, and is erased. *)
                            (* The second form is a parameter property, which stands only in
                               a class constructor. It declares a field of its name and sets
                               it from the parameter after the first "super(...)" statement
                               or else after the directive prologue. A modifier is one only
                               when a name, "{" or "[" follows it, and the parameter's name
                               otherwise. *)
parameter_modifier        = "public" | "private" | "protected" | "readonly" | "override" ;
variable_declaration      = binding_target , [ type_annotation ] ,
                            [ "=" , assignment_expression ] ;
using_binding             = binding_identifier , [ type_annotation ] , "=" ,
                            assignment_expression ;
                            (* The TypeScript parser does not read a using declaration in
                               the head of a for statement yet. *)
arrow_function            = [ "async" ] , ( identifier | [ type_parameters ] , parameters ,
                            [ return_type_annotation ] ) , "=>" ,
                            ( function_body | assignment_expression ) ;
                            (* A return type cannot follow the parameters where a ":" may end
                               a conditional's consequent or a "case" test, unless the
                               parameters have a type or a "?". "async" takes no type
                               parameters yet. *)
method_definition         = [ "async" ] , [ "*" ] , class_element_name , [ "?" ] ,
                            [ type_parameters ] , parameters , [ return_type_annotation ] ,
                            method_body
                          | "get" , class_element_name , [ "?" ] , "(" , ")" ,
                            [ return_type_annotation ] , method_body
                          | "set" , class_element_name , [ "?" ] , "(" , parameter , ")" ,
                            [ return_type_annotation ] , method_body ;
                            (* The "?" stands only in a class. *)
method_body               = function_body | ";" ;
                            (* A method of a class with no body, ended like a function
                               signature, is an overload or an abstract method and is
                               erased. A method of an object literal needs its body. *)
class_declaration         = [ "abstract" ] , "class" , identifier , [ type_parameters ] ,
                            class_tail ;
                            (* "abstract" starts a class only when "class" follows it on
                               its line. *)
decorated_class           = decorator , { decorator } , class_declaration
                          | decorator , { decorator } , "export" , [ "default" ] ,
                            class_declaration ;
                            (* A statement list item, and with "export" a module item. A
                               class expression cannot be decorated yet, and a default
                               exported decorated class needs a name yet. *)
class_expression          = "class" , [ identifier ] , [ type_parameters ] , class_tail ;
class_tail                = [ "extends" , left_hand_side_expression , [ type_arguments ] ] ,
                            [ "implements" , heritage_type_reference ,
                            { "," , heritage_type_reference } ] ,
                            "{" , { class_element } , "}" ;
class_element             = { modifier } , [ "static" , { modifier } ] , index_signature
                          | { decorator } , { modifier } , [ "static" , { modifier } ] ,
                            method_definition
                          | { decorator } , { modifier } , [ "static" , { modifier } ] ,
                            class_element_name , [ "?" ] , [ "!" ] , [ type_annotation ] ,
                            [ "=" , assignment_expression ] , ";"
                          | { decorator } , { modifier } , [ "static" , { modifier } ] ,
                            auto_accessor
                          | "static" , block_statement
                          | ";" ;
                            (* A modifier is one only when an element name or "*" follows
                               it on its line, and the element's name otherwise. An element
                               with "abstract" or "declare" is erased. A decorator stands only
                               before a method, getter, setter, field or auto-accessor of a
                               class declaration, which has a body or a value, is no
                               constructor, and is named by an identifier, a string or a
                               private name. A decorated private method, getter or setter
                               cannot use "super" yet. *)
modifier                  = "public" | "private" | "protected" | "readonly" | "override"
                          | "abstract" | "declare" ;
auto_accessor             = "accessor" , class_element_name , [ "?" ] , [ "!" ] ,
                            [ type_annotation ] , [ "=" , assignment_expression ] , ";" ;
                            (* "accessor" is one only when an element name follows it on
                               its line. A computed name must be a string or number literal,
                               and a static one needs a class with a name. *)
decorator                 = "@" , ( "(" , expression , ")"
                          | identifier , { "." , ( identifier_name | private_name ) } ,
                            [ type_arguments ] , [ arguments ] ) ;
                            (* The tokenizer reads "@" only in a TypeScript module. *)
export_declaration        = "export" , ( variable_statement | declaration | function_signature
                          | ambient_declaration | type_only_export )
                          | "export" , "default" , ( function_declaration | function_signature
                          | [ "abstract" ] , class_declaration | assignment_expression )
                          | "export" , [ "default" ] , decorator , { decorator } ,
                            class_declaration ;
                            (* The other forms are as in JavaScript. An exported function
                               signature, a default exported one included, ambient
                               declaration or type-only export exports nothing. *)

declaration               = function_declaration | class_declaration | lexical_declaration
                          | using_declaration | await_using_declaration
                          | type_alias_declaration | interface_declaration
                          | enum_declaration | namespace_declaration
                          | ambient_declaration ;
                            (* "type" and "interface" start a declaration only when a name
                               that is no reserved word follows them on their line. *)
enum_declaration          = [ "const" ] , "enum" , identifier , "{" , [ enum_member ,
                            { "," , enum_member } , [ "," ] ] , "}" ;
                            (* Builds the object TypeScript emits: each member maps its name
                               to its value, and a numeric member also maps the value back to
                               the name. A member with no initializer counts on from the one
                               before. A "const" enum is built the same way. An enum of a name
                               the scope declares already adds to that name's object. *)
namespace_declaration     = ( "namespace" | "module" ) , identifier , { "." , identifier } ,
                            namespace_body ;
                            (* No line terminator comes between "namespace" or "module" and
                               the name. Builds the function TypeScript emits, which runs once
                               with the namespace's object. A namespace of types alone is
                               erased, and one of a name the scope declares already adds to
                               that name's object. *)
namespace_body            = "{" , { namespace_element } , "}" ;
namespace_element         = statement_list_item | import_alias
                          | "export" , ( variable_statement | lexical_declaration | import_alias
                          | function_declaration | function_signature
                          | [ "abstract" ] , class_declaration | enum_declaration
                          | namespace_declaration | type_alias_declaration
                          | interface_declaration | ambient_declaration ) ;
                            (* An exported name is a property of the namespace's object, and
                               the body reads and writes that property. *)
import_alias              = "import" , identifier , "=" , identifier , { "." , identifier_name } ,
                            ";" ;
                            (* Builds "var name = A.B;", as TypeScript emits it, and declares
                               the name as "var" does. "require" and "(" after the "=" are
                               refused, since they load a CommonJS module. *)
type_alias_declaration    = "type" , identifier , [ type_parameters ] , "=" , type , ";" ;
interface_declaration     = "interface" , identifier , [ type_parameters ] ,
                            [ "extends" , heritage_type_reference , { "," , heritage_type_reference } ] ,
                            object_type ;
type_parameters           = "<" , type_parameter , { "," , type_parameter } , [ "," ] , ">" ;
type_parameter            = [ "const" ] , identifier , [ "extends" , type ] ,
                            [ "=" , type ] ;

ambient_declaration       = "declare" , ambient_element ;
                            (* "declare" starts one only when a word that can start an
                               ambient element follows it on its line. *)
ambient_element           = ( "var" | "let" | "const" ) , ambient_binding ,
                            { "," , ambient_binding } , ";"
                          | "function" , identifier , call_signature , ";"
                          | [ "abstract" ] , class_declaration
                          | [ "const" ] , "enum" , identifier , "{" , [ enum_member ,
                            { "," , enum_member } , [ "," ] ] , "}"
                          | ( "namespace" | "module" ) , identifier , { "." , identifier } ,
                            ambient_body
                          | "module" , string_literal , ( ambient_body | ";" )
                          | "global" , ambient_body
                          | type_alias_declaration | interface_declaration ;
                            (* A class here declares no name, and its members are read as
                               in any class. *)
ambient_binding           = ambient_binding_target , [ type_annotation ] ,
                            [ "=" , literal_type ] ;
ambient_binding_target    = identifier | ambient_array_pattern | ambient_object_pattern ;
ambient_array_pattern     = "[" , [ ambient_array_element ] ,
                            { "," , [ ambient_array_element ] } , "]" ;
ambient_array_element     = [ "..." ] , ambient_binding_target ;
ambient_object_pattern    = "{" , [ ambient_property , { "," , ambient_property } ,
                            [ "," ] ] , "}" ;
ambient_property          = "..." , identifier
                          | ( identifier_name | string_literal | numeric_literal ) , ":" ,
                            ambient_binding_target
                          | identifier ;
enum_member               = ( identifier_name | string_literal ) ,
                            [ "=" , assignment_expression ] ;
ambient_body              = "{" , { ";" | ambient_body_element } , "}" ;
ambient_body_element      = "import" , ( string_literal | identifier , "=" ,
                            ( "require" , "(" , string_literal , ")" | type_name )
                          | type_only_import_clause , "from" , string_literal ) , ";"
                          | "export" , ( "=" , type_name | "as" , "namespace" , identifier
                          | "default" , type_name ) , ";"
                          | "export" , type_only_export
                          | [ "export" , [ "default" ] ] , [ "declare" ] , ambient_element ;

import_declaration        = "import" , "type" , type_only_import_clause , "from" ,
                            module_specifier , [ import_attributes ] , ";"
                          | import_alias
                          | "import" , [ import_clause_with_types , "from" ] ,
                            module_specifier , [ import_attributes ] , ";"
                          | "import" , "source" , identifier , "from" , module_specifier ,
                            [ import_attributes ] , ";" ;
                            (* A type-only import is erased and its module never loaded, and
                               so is one whose named imports are all marked "type". "type"
                               before "from" or "," is a default binding named "type". *)
type_only_import_clause   = identifier | "*" , "as" , identifier | type_only_names ;
type_only_names           = "{" , [ module_export_name , [ "as" , module_export_name ] ,
                            { "," , module_export_name , [ "as" , module_export_name ] } ,
                            [ "," ] ] , "}" ;
import_specifier          = [ "type" ] , module_export_name , [ "as" , identifier ] ;
                            (* The other forms of import_clause_with_types are as in
                               JavaScript. A specifier marked "type" is erased, and "type"
                               before "as" or "}" is the name imported. *)
type_only_export          = "type" , ( "*" , [ "as" , module_export_name ] , "from" ,
                            module_specifier | type_only_names ,
                            [ "from" , module_specifier ] ) , [ import_attributes ] , ";" ;
export_specifier          = [ "type" ] , module_export_name , [ "as" , module_export_name ] ;
                            (* A specifier marked "type" is erased, and an export whose
                               specifiers are all marked so is erased whole. *)

binary_expression         = unary_expression , { binary_operator , unary_expression
                          | ( "as" | "satisfies" ) , type | "as" , "const" } ;
                            (* No line terminator comes before "as" or "satisfies", which
                               group with "<". *)
unary_expression          = update_expression
                          | ( "delete" | "void" | "typeof" | "+" | "-" | "~" | "!" | "await" ) ,
                            unary_expression
                          | "<" , type , ">" , unary_expression
                          | jsx_element ;
                            (* A type assertion. "<" also starts the type parameters of an
                               arrow function, and the two read alike up to the ">". In a
                               .tsx file "<" starts a JSX element instead. *)
jsx_element               = "<" , jsx_element_name , { jsx_attribute } ,
                            ( "/" , ">" | ">" , { jsx_child } , "<" , "/" ,
                            jsx_element_name , ">" ) ;
                            (* The closing name is the same as the opening one. *)
jsx_element_name          = jsx_identifier , { ( "." | ":" ) , jsx_identifier } ;
jsx_attribute             = jsx_identifier ,
                            [ "=" , ( jsx_string | "{" , assignment_expression , "}" ) ]
                          | "{" , "..." , assignment_expression , "}" ;
jsx_child                 = jsx_text | jsx_element | "{" , [ assignment_expression ] , "}" ;
                            (* A JSX identifier is an ASCII identifier that may also hold
                               "-". A JSX string is in quotes with no escapes, and JSX text
                               is any run of characters but "{" and "<". *)
member_expression         = ( primary_expression | "super" , property_part
                          | "new" , "." , "target" | "import" , "." , "meta"
                          | "import" , "(" , assignment_expression ,
                            [ "," , [ assignment_expression , [ "," ] ] ] , ")"
                          | "import" , "." , "source" , "(" , assignment_expression , ")" ) ,
                            { property_part | template_literal | type_arguments | "!" } ;
                            (* Type arguments with no arguments after them make an
                               instantiation expression, which is erased to the expression
                               before them. *)
call_part                 = [ type_arguments ] , arguments | property_part | template_literal
                          | type_arguments | "!"
                          | "?." , ( [ type_arguments ] , arguments | "[" , expression , "]"
                          | identifier_name | private_name ) ;
                            (* "!" is a non-null assertion, with no line terminator before
                               it. After an expression, "<" starts type arguments only when
                               the tokens up to the ">" that would close them can be type
                               arguments and the token after it is "(", a template, a token on
                               a new line or one that cannot start an expression, but not "<",
                               ">", "+" or "-"; otherwise it is the less-than operator. *)
```

`ts-parse-types.zig` reads the types, one function for each rule from `type_annotation` to `tuple_element`, `parse_parameter` in `ts-parse-functions.zig` the type of a parameter, `__parse_function_parts` the type a function or method returns and `parse_variable_declaration` in `ts-parse-statements.zig` the type of a variable. `ts-parse-type-declarations.zig` reads interfaces and type aliases, one function for each rule from `type_alias_declaration` to `type_parameter`. `parse_type_reference` reads a reserved word as the first name of a type reference, `x: break`, as TypeScript's parseTypeReference does with parseIdentifierName; its checker reports that no such type exists, but its compiler erases the type. `__parse_signature_parameters_one` reads an initializer after a signature's parameter, `(x = 1);` in an interface, which TypeScript's checker reports, and takes the nodes it added out of the tree again, since a type adds none. `parse_statement` in `ts-parse-statements.zig` reads an enum, a namespace, an interface, a type alias or an ambient declaration where only a statement may stand, `if (a) const enum E {}`, as TypeScript's parseStatement does: `is_typescript_declaration_start` finds one and `parse_typescript_declaration_statement` puts what it emits in a block, as TypeScript's emit does, declaring the name with `var` when the block stands in the module scope and with `let` in a block scope of its own anywhere else, as TypeScript chooses by its nearest lexical scope. `to_assignment_or_call_target` and `check_update_target` in `ts-parse-patterns.zig` let a call that is no optional chain, `f() = 1`, stand as the target of `=`, of a compound assignment that is not logical, of `++` and `--`, and as the left side of a for-in or for-of loop that is not `for await`: TypeScript's parser reads any left-hand side expression there and its checker reports the call with error 2364, which is no syntax error, so its compiler emits the code, and V8 runs it, in strict mode code too, by running the call and throwing a ReferenceError before anything is assigned or the value is evaluated. `lower_call_target` in `lower-references.zig` emits that, with V8's messages, "Invalid left-hand side in assignment", "Invalid left-hand side expression in prefix operation" or "in postfix operation", and, from `bind_target` in `lower-iteration.zig`, "Invalid left-hand side in for-loop" when an iteration assigns. Node's own type stripping refuses such a file, so no example compares it with node. The JavaScript parser keeps refusing it: ECMA-262 allows it only in non-strict code, in Annex B's Runtime Errors for Function Call Assignment Targets, which jsn leaves out as legacy. `parse_statement_list_item` in `ts-parse-statements.zig` and `parse_export_declaration` in `ts-parse-modules.zig` call it when `interface` or `type` starts a declaration, and put an empty statement in its place, since nothing of it runs, so `export interface` and `export type` export nothing. `__parse_function_parts` in `ts-parse-functions.zig` reads the type parameters of a function or a method, `parse_class` and `__parse_class_heritage` in `ts-parse-classes.zig` those of a class and the types of its heritage, and `parse_class_element` and `__parse_class_element_field` the `?`, `!` and type of a field. A `<` after a method's name makes it a method, in a class and in an object literal. `__parse_function_parts` reads a function or a class method with no body, which ends with `;`, a line break, a `}` or the end of the file, as a signature, and `parse_function` returns an empty statement for it and `parse_method` returns null, so `parse_class_element` adds no element. `parse_function` declares a function's name only once it has its body, so the overloads before it declare nothing. `__parse_class_element_modifiers` reads the modifiers before and after `static`, and an element with `abstract` or `declare` is read and erased. `parse_statement_list_item` in `ts-parse-statements.zig` and `parse_export_declaration` in `ts-parse-modules.zig` read `abstract class` with `is_abstract_class_start` and erase the `abstract`. `parse_parameters` erases a `this` parameter, `parse_parameter` the `?` of an optional parameter and `__parse_parameters_rest` the type of a rest parameter. A function type and a parenthesized type both start with `(`, and the parameters of a function type can be patterns, which read like object and tuple types, so `parse_parenthesized_type` reads what is between the parentheses as signature parameters and decides by whether `=>` follows: a cover grammar, which works because the parser erases both. `parse_binary_operators` in `ts-parse-operators.zig` reads `as` and `satisfies` with `__parse_binary_operators_is_type_operator` and `__parse_binary_operators_type_operator` at the precedence of `<` and erases them with their type, `parse_subscripts` in `ts-parse-member-call.zig` erases a non-null `!`, and `__parse_unary_expression_type_assertion` reads a `<` before a unary expression with `parse_type_assertion_or_type_parameters` in `ts-parse-type-declarations.zig`. A type assertion, `<T>value`, and the type parameters of an arrow function, `<T>(value: T) => value`, read alike up to the `>`, since each type parameter reads as a type, so that function reads both and the expression after the `>` decides: a cover grammar again. What can only be type parameters, such as `<T,>` or `<T extends U>`, must come before an arrow function. An arrow function's parameters are read as the parenthesized expression or async call's arguments they look like, so `parse_parenthesized_or_arrow` in `ts-parse-primary.zig` and `parse_arguments` in `ts-parse-member-call.zig` read a type annotation and a default after each element with `parse_cover_parameter_type`, `parse_conditional_expression` takes a `?` followed by `:`, `,` or `)` at the start of such an element as the `?` of an optional parameter, and `parse_arrow_return_type` reads a return type after the `)`. The parser notes where it read such a `?` or type, and refuses it when no `=>` follows. A `:` after `)` in the consequent of a conditional expression, `a ? (b) : c`, ends the consequent, and the same holds in a `case` test, so `parse_conditional_expression` and `__parse_switch_statement_cases` set the parser's `forbids_arrow_return_type`, and the assignment expression that starts next notes its start in `arrow_return_type_barred_at`, where `parse_parenthesized_or_arrow` reads no return type unless the parameters have a type or a `?`. An arrow function's expression body and a conditional's alternate inherit the bar. TypeScript reads `a ? (b): T => c : d` as an arrow function in the consequent by trying both readings; jsn reads the consequent as `(b)` and fails on the second `:`, since a recursive descent parser that reads ahead one token cannot try both. `parse_type` in `ts-parse-types.zig` reads a conditional type after the union type that is its checked type, with `__parse_type_conditional_rest`, when `extends` follows on the same line. The type after `extends`, and an `infer` type's constraint, which `parse_infer_type` reads, cannot be conditional types themselves unless they are in brackets, as in TypeScript, so the parser's `next_type_is_extends_operand` marks the next type as one and `type_is_extends_operand` keeps that mark for the level of that type, which brackets reset since they call `parse_type` again. `parse_type_assertion_or_type_parameters` marks each entry the same way, so `<T extends U>` reads as a type parameter's constraint, and a type assertion to a conditional type needs its type in brackets. `parse_template_literal_type` reads a template literal type part by part with `rescan_template_continuation`, as `parse_template_literal` does for a template literal. `parse_type_member` reads a member that starts with `[` with `__parse_type_member_bracket`, which reads one token past the name: `:` makes it an index signature, which `parse_index_signature_rest` reads, `in` a mapped type's member, which `parse_mapped_type_member_rest` reads, and anything else a computed name. `parse_object_type` refuses a mapped type's member beside other members. In a class, `__parse_class_element_index_signature` in `ts-parse-classes.zig` reads past the `[` and decides the same way, and an index signature is erased like an element with `declare`. `ts-parse-ambient.zig` reads ambient declarations, one function for each rule from `ambient_declaration` to `ambient_body_element`. `parse_statement_list_item` and `parse_export_declaration` call it when `is_ambient_declaration_start` finds `declare` and a declaration word on one line, and put an empty statement in its place. It declares no name, so a program can declare later what `declare` described, and it reads a class with `parse_class` and the class kind `ambient`, which declares no name, and drops the class's node. `is_type_only_start` in `ts-parse-modules.zig` decides whether a `type` makes an import, an export or one of their named bindings type-only. `__parse_import_declaration_type_only` and `__parse_export_declaration_type_only` read a type-only import or export and `skip_module_specifier` its module specifier without telling the module request listener, so the module is never loaded, and `__parse_import_declaration_clause` and `parse_export_named_specifiers` erase a named binding marked `type`, and the whole import or export when every named binding is marked so. TypeScript also erases an import whose bindings are only used as types, unless `verbatimModuleSyntax` is set. Node runs a TypeScript file's imports as written and loads the module for its side effects, so jsn keeps such an import when the module exists, and erases it only when the module does not exist, where node fails and TypeScript's JavaScript runs: `ts-parse-elision.zig` finds the import declarations none of whose bindings is read as a value, `finish_module` in `ts-parser.zig` returns them once the module is read, and `__compile_erase_missing_imports` in `compiler.zig` turns each whose module does not exist into an empty statement and drops its module request. `ts-parse-enums.zig` reads an enum declaration and builds the JavaScript the TypeScript compiler emits for it, `var E; (function (E) { E[E["A"] = 0] = "A"; })(E || (E = {}));`, in the syntax tree, with the builders of `ts-build-nodes.zig`. A `let` takes the place of the `var` inside a function or a block. `parse_enum_member` reads a number as a member's name too, `enum E { 1 }`, which TypeScript's checker reports but its emit keeps, so `build_member_name` writes the number itself as the key and the reverse entry's value, `E[E[1] = 0] = 1`. `parse_enum_members` counts each member with no initializer on from the member before, as a number, and rewrites each reference in an initializer to a member of the enum, of this declaration or of an earlier declaration of the same name in the same scope, to `E.name`, which is what TypeScript emits. It finds those references by recording every identifier reference read while the members are read, in the parser's `references`, with the depth of the scope that declares the name, and `rewrite_references` rewrites those that no nearer scope declares. `parse_scopes.remember_members` keeps the members of each enum and namespace until its scope ends, so a declaration that adds to one reads them. `ts-parse-namespaces.zig` reads a namespace declaration and builds the function TypeScript emits, `var N; (function (N) { ... })(N || (N = {}));`, or with a dotted name one such function inside another. The body reads the namespace's object through the function's parameter, which takes the namespace's name, unless a scope in the body declares that name as a value, as in `namespace A { class A {} }`: then `watch_namespace_name` in `ts-parse-scopes.zig`, which `declare` tells of each name, notes it, and `__rename_namespace_object` names the parameter `A_1`, or `A_2` and on when the body uses that name, as TypeScript does, so the body's own `A` stays the class. The body's references to the object get a string of their own, so the rename finds them among the body's nodes without touching the program's own references to the name. `parse_namespace_element` turns each exported declaration into the code TypeScript emits: an exported variable becomes an assignment to the namespace's property and each reference to it in the body becomes the property, and an exported function, class, enum or namespace is set as a property after its declaration. A namespace whose body holds only types, `__runs_code` counts, is erased. A function declaration counts as code even when it is only an overload signature with no body, `namespace M { function foo(); }`, as TypeScript's getModuleInstanceState counts every function declaration, so the namespace gets its empty function and object. An exported variable or import alias in the body declares no name in the body's scope, through the scope state's `skips_declarations_at`, since the compiler turns it into properties of the namespace's object, `M.Point = 1;`, and declares no variable, so `export class Point {}` and `export var Point = 1;` in one body do not clash. An ambient declaration of a value in the body, `declare var`, `declare function`, `declare class` or `declare enum`, or an ambient namespace whose body declares one, emits nothing but still counts, because TypeScript's getModuleInstanceState counts it as instantiating the namespace, so the namespace gets its empty function and object, as TypeScript emits it: `parse_ambient_declaration` in `ts-parse-ambient.zig` returns whether it declared a value, and `parse_namespace_element` counts that. jsn reads one file at a time, as `transpileModule` does, so a `declare const enum` counts too. An enum or a namespace of a name the scope declares already, by `is_declared_in_current_scope`, builds only the expression statement, so `export` adds no export for it. `ts-parse-parameter-properties.zig` reads a parameter property, which `parse_parameter` in `ts-parse-functions.zig` hands it when `parse_parameters` reads a constructor's parameters, as `parse_class_element` in `ts-parse-classes.zig` marks with the parser's `reads_constructor_parameters`. `build_constructor_parts` puts `this.name = name;` for each into the constructor's body and returns a field for each, which `prepend_fields` puts at the start of the class body, as TypeScript emits them for an ES2022 target. `in` and `out` on a type parameter are not read yet. `parse_return_type` in `ts-parse-types.zig` reads an assertion signature, `asserts value is Type`, with `__parse_return_type_asserts` when a name follows `asserts` on its line, and erases it. `parse_infer_type` reads a `?` after an `infer` type's constraint as the start of a conditional type whose checked type is the `infer` type, `infer U extends number ? 1 : 0`, unless the `infer` type is itself the type after an outer `extends`, whose `?` it is, as `type_is_extends_operand` says. `parse_type_member` reads a `get` or `set` accessor signature in an interface or an object type when `__parse_type_member_is_accessor` finds a name or a `[` after the word on its line. `parse_ambient_binding_target` in `ts-parse-ambient.zig` reads what an ambient variable binds, a name or, with `parse_ambient_array_pattern` and `parse_ambient_object_pattern`, a binding pattern, which TypeScript reports as an error but emits nothing for. `ts-parse-import-aliases.zig` reads an import alias, `import a = A.B;`, at the top level of a module, where `__parse_module_item_tree` in `ts-parser.zig` calls it, and in a namespace's body, where `parse_namespace_element` in `ts-parse-namespaces.zig` does. `is_import_alias_start` looks two tokens past the `import` for the `=`, `parse_exportable_import_alias` declares the name as an alias, which clashes with no other declaration, as TypeScript's checker reports such a clash, and builds `var a = A.B;`, and `parse_import_alias_target` reads the dotted name, whose first name is a reference that a namespace rewrites like any other. An exported alias in a namespace, `export import a = A.B;`, goes through `push_exported_declarators`, as an exported variable does, and becomes `N.a = A.B;`. An alias that is not exported counts as no code in a namespace, as TypeScript's getModuleInstanceState counts it. TypeScript leaves out an alias that nothing reads as a value, unless it is exported, or stands at the top level of a file with no import or export, and stands for a value, as its shouldEmitImportEqualsDeclaration decides, and so does jsn: `ts-parse-elision.zig` resolves each identifier the parser reads as a reference to the innermost declaration of its name at that moment, and marks the alias or import binding it names, with whatever that alias's target names, as TypeScript's markAliasSymbolAsReferenced does; a name nothing declares yet is resolved against the module's names at the end. An alias stands for a value unless the first name of its target is a namespace of types alone, which `note_type_name` notes, and nothing deeper declares that name as a value, or a namespace of this file whose exported values do not include the target's second name, as `is_remembered_member_or_unknown` in `ts-parse-scopes.zig` checks; any other name counts as a value, an interface and a name nothing declares too, as TypeScript's compiler resolves them as unknown symbols when it compiles one file. `finish_module` empties the statement of each alias left out once the module is read. A reference read in what turns out to be an arrow function's parameters still counts, which only keeps an alias TypeScript would leave out, and a name a nested function declares later with `var` or `function` counts as the alias. `parse_export_declaration` in `ts-parse-modules.zig` reads `export import a = A.B;` at the top level of a module as `export var a = A.B;`, as TypeScript emits it, and erases an export assignment, `export = value;`, value and all, as TypeScript's compiler leaves it out of an ES module, which its checker reports. `__parse_definite_assignment_assertion` in `ts-parse-statements.zig` erases the `!` of `let x!: number`. `parse_parameter_property` erases the modifiers of a parameter outside a class constructor, `function f(public x)`, with no property, as TypeScript's compiler emits it though its checker reports it. `skip_signature_modifiers` in `ts-parse-parameter-properties.zig` erases them the same way in a signature's parameters, which `__parse_signature_parameters_one` in `ts-parse-types.zig` reads, and in an arrow function's parentheses, which `parse_parenthesized_or_arrow` in `ts-parse-primary.zig` reads, where they make the parentheses parameters that need `=>`. `is_signature_modifier_start` takes `readonly` as a modifier there only with a name after it and then `:`, `,`, `?`, `=` or `)`, since `(readonly string[])` is a parenthesized readonly array type, the way TypeScript's own parser tells them apart. `parse_import_type` in `ts-parse-types.zig` reads an import type, `import("module").Name<T>`, also after `typeof`, and erases it without telling the module request listener, so the module is never loaded. `parse_heritage_type_reference` reads each reference of an `implements` list and of an interface's `extends` list, and takes `?.` between the names, as TypeScript's parser does, which reads such a reference as an expression. `parse_function` reads an exported default function with no body as an overload signature, as it reads a declaration's, and `parse_export_default_declaration` in `ts-parse-modules.zig` erases it and adds no export for it. `ts-parse-auto-accessors.zig` reads an auto-accessor, `accessor name = value;`, which `parse_class_element` in `ts-parse-classes.zig` hands it when `is_auto_accessor_start` finds `accessor` and a name on its line after the modifiers and `static`. `parse_auto_accessor` reads the name, and the rest with `__parse_class_element_field`, and `build_auto_accessor` turns the field into the private field that holds the value and builds a getter and a setter of the name that read and write it, through `this`, or through the class's name for a static one, which `parse_class` notes in `ClassState.name`. `parse_class_element` pushes the field and the getter onto the scratch stack and returns the setter. Once the body is read, `name_storage` names each field `#name_accessor_storage`, or `#name_1_accessor_storage` and on when a private name in the class body, a nested class's included, has that name already, as TypeScript emits them for an ES2022 target. An accessor whose name is not an identifier or a private name is named after `_a`, `_b` and on, counted over the module in the parser's `auto_accessor_count`. An auto-accessor with a computed name that is not a literal, whose getter and setter would each run it, and a static one in a class with no name, which TypeScript reads through a variable it adds, are refused. `parse_subscripts` in `ts-parse-member-call.zig` reads the type arguments of a call, a `new` expression, a tagged template or an instantiation expression, `make<string>("a")`, `new Map<string, number>()` or `const make = create<string>;`, and erases them, once `is_type_arguments_ahead` in `ts-parse-type-arguments.zig` says that the `<` starts type arguments. The parser reads ahead one token and never goes back, so the rule cannot try to read type arguments and fall back to `<` as TypeScript does. It looks ahead instead: `peek_at` in `ts-parser.zig` reads the tokens after the `<` into the parser's `lookahead`, which `advance` takes from later, with copies of their texts in `lookahead_texts`, since the tokenizer reuses its buffers. `scan_token` follows the brackets and angle brackets up to the `>` that closes the first `<`, and refuses a token that cannot be part of type arguments, such as `;` or `?` outside brackets, `&&`, `=` or a `/`, and two names side by side unless the first is a word like `keyof` or the second a word like `extends`, so `a < b` at the end of one line and `c > (d)` on the next stay comparisons. `can_follow_type_arguments` then checks the token after the `>`. A `/` or a `}` that the parser rescans as a regular expression or the end of a template substitution is always the last token the rule reads, so the rescan still finds the tokenizer just after it. `__parse_subscripts_optional` erases the type arguments of an optional call, `a?.<T>(b)`, and `parse_left_hand_side_or_arrow` lets `async` followed by `<` turn into an async arrow function with type parameters, `async <T>(value: T) => value`. TypeScript reads type arguments by trying to parse a type, so text that reads as type arguments token by token but not as types, such as `a < (b, c) > (d)`, is a syntax error in jsn where TypeScript reads comparisons. `ts-parse-decorators.zig` reads decorators, one function for each rule from `decorated_class` to `decorator`, and builds the JavaScript that decorates the class, as [TypeScript decorators](typescript-decorators.md) explains. `parse_statement_list_item` in `ts-parse-statements.zig` calls `parse_decorated_class` at an `@`, which reads the decorators and hands them to `parse_class` in `ts-parse-classes.zig` in the parser's `class_decorators`. `parse_class_element` reads an element's decorators and `note_element` notes the element they decorate in `ClassState.decorated`, and `parse_parameter` in `ts-parse-functions.zig` erases a parameter's decorators with `parse_parameter_decorators`. Once the body is read, `build_decorated_class` turns a class with decorators into a `let` of its state and its name, and `parse_module_item` in `ts-parser.zig` adds the import of the helpers at the end of the module. An exported decorated class, `@d export class C {}`, `export @d class C {}` or either with `default`, goes to `parse_exported_decorated_class`, from `parse_decorated_class` or from `parse_export_declaration` and `parse_export_default_declaration` in `ts-parse-modules.zig`. The `let` would export the state with the class as an exported declaration, so the class is built as a plain declaration and its export, `export { C }` or `export { C as default }`, waits in the parser's `pending_export` for `parse_module_item` to return as the next item, built by `build_pending_export`. Decorators on an anonymous class expression that no declarator names (a decorated class expression with a name is built by `build_decorated_class_expression`, as [TypeScript decorators](typescript-decorators.md#decorated-class-expressions) explains) or a default exported class with no name, on an element with a computed name or a number for a name, and a decorated private method that uses `super`, `import a = require("m")` and `using` declarations are not read yet. Dotted namespaces that add to one another, `namespace A.B` after `namespace A.C`, do not read each other's members, and a name that a nested function declares later with `var` or `function` is still rewritten as a member. `ts-parse-jsx.zig` reads the JSX elements of a `.tsx` file, one function for each rule from `jsx_element` to `jsx_child`, and builds the factory calls of TypeScript's React emit, as [TypeScript JSX](typescript-jsx.md) explains. `parse_unary_expression` in `ts-parse-operators.zig` calls `parse_jsx_element` at a `<` when `is_jsx_start` finds that the tokenizer reads JSX, which the compiler sets for a `.tsx` file. Fragments, `<>...</>`, type arguments on an element, an element or fragment as an attribute's value, a spread child, `{...children}`, and HTML entities such as `&amp;` in text are not read yet. `jsn --parse` reads every file with the JavaScript parser.

## What compiles

Every module that keeps to the parser's grammar compiles, and its code runs as ECMAScript 2025 says. That covers:

- Every statement and declaration: `var`, `let`, `const`, functions, classes with private and static members, `if`, `switch`, every loop, labels, `try`, `catch` and `finally`. Every module is strict mode code, as the specification makes it.
- Every expression: the operators, number and BigInt arithmetic, optional chaining, template literals and tagged templates, regular expression literals, destructuring, spread and rest, `new.target`, `super` and `import.meta`.
- Generators, async functions, async generators, `for await` and top-level `await`.
- Every built-in object of ECMAScript 2025, and the Node globals `console` and the timer functions.

`eval` is not supported. jsn compiles a program ahead of time, so it has no compiler at run time that could run source text in the scope of the code that calls `eval`, and supporting it would make every function that might call it keep its variables by name. So a direct call `eval(...)` is a compile-time error, reported with file, line and column like a syntax error: `eval is not supported: jsn compiles programs ahead of time`. The global `eval` function, reached by an indirect call such as `(0, eval)(text)` or `globalThis.eval(text)`, throws an `EvalError` with the same message. The name `eval` is otherwise fine: a property named `eval`, `typeof eval` and passing the function around all work.

The `Function` constructor is not supported for the same reason: it compiles source text at run time. `new Function(...)` and `Function(...)` with arguments, and the constructors of the other function kinds (`AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction`, reached through the `constructor` property of such a function), convert their arguments to strings and then throw an `EvalError`, for example `Function is not supported: jsn compiles programs ahead of time`. `new Function()` with no arguments makes an empty function named `anonymous`, since there is no source text to compile.

[runtime.md](runtime.md) explains how the runtime gives compiled code its values, objects, built-ins and event loop.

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

- A module path in a static `import`, an `export ... from` or an `import()` names another file relative to the directory of the module that imports it, for example `"./greetings.js"` or `"../lib/greetings.js"`. The compiler reports an error when the file cannot be read, at the module path in the first import of that file in load order.
- An import with `with { type: "json" }` imports a JSON file. Its default export is the parsed value. YAML, TOML, CSV and other data files can be imported too, as [data-imports.md](data-imports.md) explains.
- Each file is loaded once and evaluated once, however many modules import it and by whatever path. Two paths name the same file when they are the same after resolving their `.` and `..` segments.
- Every module that a static import or an `import()` with a string literal names is compiled into the executable. An `import()` with any other specifier returns a rejected promise.
- Imported bindings are live: an importer sees the exporter's current value. The compiler reports a `SyntaxError` for an import of a name the exporter does not export, or exports ambiguously through `export *`.
- A module that only `import()` or `require` reaches, and that cannot run because it or a module it imports statically breaks the grammar, imports a file that does not exist, or imports a name that does not resolve, does not stop the compile. The `import()` of it rejects when it runs, with a `SyntaxError`, or a `TypeError` for a missing file, as node's does, and a `require` of it throws that error. The error's message is the compile error, after the path, line and column it is at. What the entry module imports statically must load and link, so an error there is still a compile error.
- A source phase import, `import source name from "m"` or `import.source("m")`, asks for a module's source object. A JavaScript module has none, as node says for one, so the declaration is a `SyntaxError` when the module graph links: a compile error in what the entry module imports statically, and a rejection of the `import()` that loads it otherwise. `import.source(...)` returns a promise that rejects with node's `SyntaxError` with the code `ERR_SOURCE_PHASE_NOT_DEFINED`, or with the error of a module that could not be loaded, and never runs the module. Its argument is one assignment expression, with no options and no trailing comma, and `source` is still an ordinary name everywhere else: `import source from "m"` is a default import named `source`.
- Modules may import each other in a cycle. The runtime evaluates the module graph in the order the specification gives, and a module with top-level `await` delays the modules that import it until it finishes.
- A program whose entry module is still waiting when nothing is left to run, because a top-level `await` never settled, prints node's `Warning: Detected unsettled top-level await at <file URL>:<line>` for each module still waiting, with the source line and a caret under the `await`, and exits with code 13.
- A module namespace object answers `name in namespace` from the module's export names, without reading the binding, so it gives `true` for an exported `let` even before the exporting module has run. Reading that binding before then throws a `ReferenceError`.
- The load order of the modules is the entry module first, then breadth first through the imports, in the order each module declares them, with each file in it once. The compiler loads files in parallel and they finish in any order, but the executable and the errors follow the load order, so the same files always give the same executable and the same error.
- A file can be any size. The compiler reads each file as a stream and never holds a whole file in memory, except a JSON module and the second read of a module with an `await`, which [front-end.md](front-end.md#memory) explains.

## Meaning

- Running the program evaluates the entry module and every module it imports, then runs the event loop until nothing is left that keeps the program alive, as [event-loop.md](event-loop.md#what-keeps-a-program-alive) explains.
- `console.log` and its relatives write each line to standard output, or standard error for `console.error` and `console.warn`, formatted as Node v26 formats it. A failed or short write ends the program with exit code 1.
- The program exits with code 0 when it finishes. An exception or a promise rejection that no code handles prints `Uncaught` and the value to standard error, and the program exits with code 1.
- Every call that has not finished yet takes space on the stack. A program that recurses without end runs until the stack runs out, and the operating system then ends it: Linux and macOS with the signal `SIGSEGV`, which a shell reports as exit code 139, and Windows with the exception code `STATUS_STACK_OVERFLOW` (`0xC00000FD`). Everything it wrote before that has already gone to standard output.
- jsn's ECMA-402 (`Intl`) has locale data for English only, as [intl.md](intl.md) explains. Its services give Node v26's output for `en` and `en-US`, and any other locale falls back to `en-US`. `Intl.Locale` is the exception: it knows every language, script and region, and its likely subtags and locale facts match Node v26's. `Intl.PluralRules` also knows German and Indonesian. `String.prototype.localeCompare` compares as `Intl.Collator` does. The `toLocaleString` family (`Number`, `BigInt`, `Date` with `toLocaleDateString` and `toLocaleTimeString`, and the arrays that call them) accepts `locales` and `options` and always writes Node v26's `en-US` form: numbers grouped with `,` and at most three fraction digits, dates as `1/31/2024, 10:05:09 PM`. Any other locale falls back to `en-US`. Of the `Date` options, `timeZone` (`UTC` or local time), `hour12`, `weekday`, `year`, `month`, `day`, `hour`, `minute` and `second` are read; the `Number` options are ignored.

## Errors

Every compile error is printed with its file, line and column, a message and the code it is in, as [errors.md](errors.md) shows, or as `<file>:<line>:<column>: <message>` with `--error-format=short` and from `--parse`. `<file>` is the path of the module the error is in, relative to the directory the compiler runs in, with its `.` and `..` segments resolved. The compiler reports every error it finds, in load order, and within a module in the order of the file.
