# The jsn language

jsn compiles a small subset of JavaScript: one function that prints lines with `console.log`, followed by one call to that function. The whole language is what `examples/hello.js` uses:

```js
function main() {
  console.log("Hello, world!")
}

main()
```

## Grammar

The grammar is in EBNF (ISO 14977). Text in double quotes is a terminal. `console` and `log` are identifiers whose text the parser checks.

```ebnf
program              = function_declaration , entry_call ;
function_declaration = "function" , identifier , "(" , ")" , "{" , { log_call } , "}" ;
log_call             = "console" , "." , "log" , "(" , string_literal , ")" ;
entry_call           = identifier , "(" , ")" ;
```

## Tokens

```ebnf
identifier     = identifier_start , { identifier_start | digit } ;
identifier_start = letter | "_" | "$" ;
letter         = "A" | ... | "Z" | "a" | ... | "z" ;
digit          = "0" | ... | "9" ;
string_literal = '"' , { string_character } , '"' ;
string_character = ? any byte except '"', "\" and a line feed ? ;
punctuator     = "(" | ")" | "{" | "}" | "." ;
whitespace     = " " | ? tab ? | ? carriage return ? | ? line feed ? ;
```

The identifier `function` is a keyword. Whitespace separates tokens and the tokenizer skips it. Statements follow one another with or without whitespace between them.

## Meaning

- The entry call names the declared function. The compiler reports an error when it names another one.
- Running the program runs the function body: each `log_call` writes its string, then a line feed, to standard output.
- The program exits with code 0 when every write succeeds. It exits with code 1 as soon as a write fails or writes fewer bytes than asked.
