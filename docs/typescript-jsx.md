# TypeScript JSX

A `.tsx` file can hold JSX elements, `<ul id="list"><li>{count}</li></ul>`, which the TypeScript parser reads and turns into the JavaScript that TypeScript's React emit (`"jsx": "react"`) makes: a call of a factory function for each element.

```js
h("ul", { id: "list" }, h("li", null, count))
```

The examples are in [examples/typescript/jsx](../examples/typescript/jsx), checked by [test-typescript-jsx.sh](../scripts/test-typescript-jsx.md), and the grammar is in [language.md](language.md#the-typescript-parsers-grammar).

## What an element becomes

- **The factory.** `React.createElement`, unless a block comment holds `@jsx name`, as `/** @jsx h */`, which names the factory every element of the file calls. A dotted name, `my.h`, reads as members.
- **The tag.** A string for an intrinsic element, whose name starts with a lower case letter or holds `-`, as `"div"`, `"svg:rect"` or `"my-element"`. Otherwise the component the name refers to, `List` or `ui.List`. A name with `:` that starts with a capital letter is refused.
- **The attributes.** `null` when there are none, otherwise an object: `name="text"` gives the string, `name={value}` the value, a name alone `true`, and `{...value}` spreads an object into it. A name with `-` or `:` is a string key.
- **The children.** Each child after the attributes: an expression in `{ }`, an element, or text. An empty `{ }`, or one with only a comment, is no child. Text loses its whitespace at each line's ends, except at the start of the first line and the end of the last, lines left empty are dropped and the rest are joined by one space, so text that is only whitespace across lines is no child.

## How it is read

```mermaid
flowchart LR
    tokens["parser at `<`"] --> element["ts-parse-jsx.zig reads the tag byte by byte"]
    element -- "{ }" --> parser["parser reads the expression's tokens"]
    parser -- "}" --> element
    element -- "last >" --> next["parser reads the next token"]
```

`parse_unary_expression` in `ts-parse-operators.zig` calls `parse_jsx_element` in `src/lib/ts-parse-jsx.zig` at a `<` when the tokenizer's `reads_jsx` is set, which `__compile_load_file_parse_typescript` in `compiler.zig` sets for a file whose name ends in `.tsx`. In a `.tsx` file `<` never starts a type assertion, as in TypeScript, but it can start the type parameters of an arrow function. `is_arrow_type_parameters` decides with the rule of TypeScript's `isParenthesizedArrowFunctionExpression`: a name, after `const` or not, and then a `,`, an `=`, or `extends` before anything but `=`, `>` or `/`. So `<T,>(value: T) => value` and `<T extends object>(value: T) => value` are arrow functions and `<T>(value)</T>` is an element. `is_jsx_type_parameters` in `tokenizer.zig` looks ahead over the bytes without reading them, as far as the reader's buffer goes.

JSX does not split into the tokens of JavaScript: text holds any character, and a name holds `-`. So once the parser has read the `<`, the JSX rules read the element a byte at a time with the tokenizer's jsx functions in `src/lib/tokenizer.zig`: `skip_jsx_whitespace`, `peek_jsx_byte`, `take_jsx_byte`, `read_jsx_name`, `read_jsx_string` and `read_jsx_text`. The text of a name, string or text is in the tokenizer's buffer until the next read, so the rules copy it into the tree's strings at once. At a `{`, the rule takes the byte and calls `advance`, so the parser reads the expression inside with its usual tokens, up to the `}`. The tokenizer then stands just after the `}`, and the rule goes on a byte at a time. This needs the parser to have read no token past the `<` or the `}`, so `parse_jsx_element` and `parse_jsx_expression_end` fail when the parser holds a token it peeked. After the element's last `>`, `parse_jsx_element` calls `advance` to read the token after it.

`__skip_block_comment` in the tokenizer stops at `@` in a comment when it reads JSX, and `__skip_block_comment_jsx_pragma` keeps the name after `@jsx` in `jsx_factory`, which `__parse_jsx_element_factory` reads. `trim_jsx_text` trims text as TypeScript's `fixupWhitespaceAndDecodeEntities` does.

## Not read yet

Fragments, `<>...</>`, and the `@jsxFrag` comment, type arguments on an element, an element or fragment as an attribute's value, a spread child, `{...children}`, HTML entities such as `&amp;` in text and strings, and the automatic runtime of `"jsx": "react-jsx"`, which imports its factory from `react/jsx-runtime`.
