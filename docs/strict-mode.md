# Strict mode and non-strict mode

ECMAScript runs code in one of two modes. Strict mode code follows stricter rules: some words are reserved, some mistakes throw instead of passing silently, and `this` is never replaced. Non-strict code, ECMAScript's non-strict mode, follows the older rules. jsn runs each piece of code in the mode node runs it in.

## Which code is which

| Code | Mode |
| --- | --- |
| An ES module (`.mjs`, a `.js` file of a `"type": "module"` package, or one whose syntax makes it a module) | strict, all of it |
| A CommonJS module (`.cjs`, a `.js` file of a `"type": "commonjs"` package or with no `"type"` and no module syntax) | non-strict, unless it starts with a `"use strict"` directive |
| A function, arrow function or object literal method | the mode of the code around it, or strict when its body starts with `"use strict"` |
| A class, from its name and `extends` on, with its methods, fields and static blocks | strict, always |
| A TypeScript file | as the JavaScript file of the same format |

So non-strict code only ever comes from a CommonJS module.

```mermaid
flowchart LR
    file[CommonJS file] --> wrapper[commonjs.zig wraps it in a function]
    wrapper --> parser[parser reads that function's body as non-strict]
    parser --> tree["Function and ArrowFunction nodes with is_non_strict"]
    tree --> lowering[lowering picks the non-strict runtime calls]
    lowering --> runtime["jsn_non_strict_this, jsn_set_property_non_strict, ..."]
```

## What each mode accepts and does

| | Strict mode | Non-strict mode |
| --- | --- | --- |
| `implements`, `interface`, `let`, `package`, `private`, `protected`, `public`, `static` as names | a syntax error | allowed |
| `yield` as a name outside a generator | a syntax error | allowed |
| `eval` or `arguments` as a binding or an assignment target | a syntax error | allowed |
| `delete x` of a name | a syntax error | false for a declared binding, otherwise deletes the global object's property |
| `x = 1` where no scope declares `x` | ReferenceError | makes a property of the global object |
| `o.p = 1` where the write fails, such as on a frozen object | TypeError | ignored |
| `delete o.p` where `p` cannot be deleted | TypeError | false |
| `this` in a function called with `undefined`, `null` or a primitive | as given | the global object, or the primitive's wrapper object |
| assignment to a function expression's own name | TypeError | ignored |
| `arguments.callee` | an accessor that throws | the function |
| `with` | a syntax error | not supported yet (see below) |

## Parsing

The compiler compiles a CommonJS module as the body of a function inside an ES module ([module-formats.md](module-formats.md)), so the parser would read it as module code, which is strict. The compiler tells the parser where the `{` that opens that function's body stands, in `Parser.commonjs_body`: line 1, at the last column of the text written before the module's own (`commonjs.check_prefix` for the parse that checks a CommonJS module in `__compile_check_commonjs`, the wrapper's head in `__compile_lower_wrapped`). `parse_function_body` in `parse-functions.zig` starts that body as non-strict code. Only the compiler sets the field, after `init_parser`, so a program's own code can never be read as non-strict through it.

`Context.is_strict` in `parser.zig` says whether the code at the parser's place is strict:

- A function, an arrow function and a method of an object literal take it from the code around them; a class, from its name and heritage on, is always strict (`parse_class` in `parse-classes.zig`), and so are its methods (`parse_method`).
- A `"use strict"` directive in a function body makes the rest of the function strict. Its parameters, already read as non-strict code, are checked again (`check_strict_parameter_names` in `parse-patterns.zig`).
- `is_reserved_here` in `parser.zig` gives the reserved words of the code here. Non-strict code may use `implements`, `interface`, `let`, `package`, `private`, `protected`, `public` and `static` as names, and `yield` outside a generator.
- Non-strict code may bind and assign `eval` and `arguments` (`check_identifier`, `__check_assignable_name`) and `delete` a name (`check_delete_operand`).
- `let` is a name in non-strict code. `is_let_declaration_start` in `parse-statements.zig` reads it as the start of a declaration only before a `[`, a `{` or a name, as ECMAScript does, and `parse_statement` reads a `let` that is not before `[` as an expression where a statement must stand, so `if (a) let` followed by a line break is `if (a) let;`.

The parser records the result on each Function and ArrowFunction node as `is_non_strict`. The TypeScript parser (`ts-parser.zig` and the `ts-parse-*.zig` files) does the same, as CLAUDE.md asks.

## Lowering and the runtime

`FunctionSpec.is_non_strict` and `FunctionLowering.is_non_strict` carry the node's flag into the lowering, and `function_info_flags` sets the FunctionInfo's `is_strict` bit only for strict mode code. Strict mode code is lowered as it always was. Where non-strict mode differs, the lowering calls a non-strict runtime function instead:

| Code | Strict mode | Non-strict mode |
| --- | --- | --- |
| `this` in a function called with `undefined`, `null` or a primitive | as given | the global object, or the primitive's wrapper object: the prologue calls `jsn_non_strict_this` (`emit_prologue` in `lower-functions.zig`) |
| `x = 1` where no scope declares `x` | ReferenceError (`jsn_set_global`) | makes a property of the global object (`jsn_set_global_non_strict`) |
| `o.p = 1` where the write fails | TypeError (`jsn_set_property`) | ignored (`jsn_set_property_non_strict`) |
| `delete o.p` where `p` cannot be deleted | TypeError (`jsn_delete_property`) | false (`jsn_delete_property_non_strict`) |
| `delete x` | a syntax error | false for a declared binding, otherwise the global object's property is deleted (`jsn_delete_global`) |
| assignment to a function expression's own name | TypeError | ignored (`assign_binding` in `lower-context.zig`) |
| `arguments.callee` | an accessor that throws (`jsn_arguments_create`) | the function (`jsn_arguments_create_non_strict`) |

`put_reference` and `lower_delete` in `lower-references.zig` pick the functions, and the runtime functions are in `src/runtime/exports.zig` and `src/runtime/exports-elements.zig`.

## Not done yet

- A `with` statement is refused with "jsn does not support the `with` statement yet." ECMA-262 does not call `with` legacy, though MDN marks it deprecated, so whether to leave it out as a legacy feature is not decided yet.
- A non-strict function's arguments object is not mapped: writing `arguments[0]` does not change the first parameter, and the other way round, as it does in node.
- Non-strict code cannot yet name two parameters the same, which ECMAScript allows for a function with a simple parameter list.
- `await` is still a reserved word in a CommonJS module, where node reads it as a name outside an async function.
- A legacy octal literal such as `010` and an octal escape such as `"\01"` are refused, since they are legacy features (Annex B) that CLAUDE.md leaves out.
