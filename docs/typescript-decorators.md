# TypeScript decorators

A decorator is a function that runs on a class or a class element while the class is defined, and can replace it, give a field its first value or add code that runs when an instance is made. TypeScript reads the decorators of ECMAScript's decorators proposal, `@name`, `@name.member(arguments)` and `@(expression)`, before a class declaration and before its methods, getters, setters, fields and auto-accessors. jsn reads them in a TypeScript module and builds the JavaScript that decorates the class, which works as the JavaScript `tsc` emits for an ES2022 target. This doc explains how, for a person about to change it. [language.md](language.md#the-typescript-parsers-grammar) gives the grammar, and [front-end.md](front-end.md) the rest of the TypeScript parser.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/lib/tokenizer.zig` | The `at` token, which the tokenizer gives for `@` only when its `reads_decorators` is set. `init_parser` in `ts-parser.zig` sets it, so `@` stays an error in a JavaScript module. |
| `src/lib/ts-parse-decorators.zig` | Reads decorators, notes the elements they decorate and builds the decorated class and the import of the helpers. |
| `src/lib/ts-parse-classes.zig` | `parse_class` takes the class's decorators from the parser's `class_decorators`, reads each element's decorators, records the references to the class's name and hands a decorated class to `build_decorated_class`. |
| `src/lib/ts-parse-statements.zig` | `parse_statement_list_item` calls `parse_decorated_class` at an `@`. |
| `src/lib/ts-parse-functions.zig` | `parse_parameter` erases a parameter's decorators. |
| `src/lib/ts-parser.zig` | `parse_module_item` adds the import of the helpers at the end of a module that decorates a class. |
| `src/runtime/builtins/node-typescript-decorators.zig` | The helpers a decorated class calls when it runs, the native `node:internal/typescript-decorators`, following tslib's `__esDecorate` and `__runInitializers`. |
| `src/lib/compiler.zig` | `__compile_allows_typescript_import` lets a TypeScript module import the helpers, though they are an internal module. |

## What a decorated class becomes

`build_decorated_class` turns a decorated class declaration into a `let` of two names: the class's state, which evaluates every decorator first, where the class stands, and the class's own name, which takes the decorated class:

```js
let __jsn_decorated_1 = H.prepare([sealed], [[logged], [double]]),
    C = (class C {
        static { H.decorate(this, __jsn_decorated_1, [["method", "add", false],
            ["field", "factor", false]]); }
        #__jsn_decorated_1_start = H.startInstance(this, __jsn_decorated_1);
        add() { ... }
        factor = H.initialize(this, __jsn_decorated_1, 1, 3);
        #__jsn_decorated_1_end = H.endInstance(this, __jsn_decorated_1);
        static { H.finishClass(this, __jsn_decorated_1); }
    }, __jsn_decorated_1.value);
```

`H` is `__jsn_typescript_decorators`, the module's `import * as` of the helpers, and `N` in `__jsn_decorated_N` counts the decorated classes of the module, in the parser's `decorated_class_count`. The decorators stay expressions of the module, so a decorator can use the names, `this`, `yield` and `await` of the code around the class.

```mermaid
flowchart TD
    prepare["H.prepare: evaluate the class's and the elements' decorators"] --> define["define the class"]
    define --> decorate["first static block, H.decorate: decorate each element in four passes, then the class"]
    decorate --> statics["static fields, each through H.initialize"]
    statics --> finish["last static block, H.finishClass: extra initializers of the last static field and the class"]
    finish --> value["the class's name takes __jsn_decorated_N.value"]
    value --> instance["each new instance"]
    instance --> start["#__jsn_decorated_N_start, H.startInstance: the instance methods' extra initializers"]
    start --> fields["instance fields, each through H.initialize"]
    fields --> end_hook["#__jsn_decorated_N_end, H.endInstance: the last instance field's extra initializers"]
```

The body gets the two hooks only where they have work: the static blocks always, and the two private fields only when an instance element is decorated. `__build_body` puts them around the class's own elements.

## Records

`decorate` takes one record for each decorated element, in source order, which `__build_record` builds: `[kind, name, isStatic]`, where the kind is the context's `kind` and a private element's name keeps its `#`. A decorated field's or accessor's value becomes `H.initialize(this, state, index, value)`, with `void 0` when the field has none, so its decorators' initializers run as the field gets its value.

Only the class's own code can reach a private element, so `__build_record_private` gives a private element's record five more items: arrow functions for the context's `access.has`, `access.get` and `access.set`, `null` where the kind has none, and the element's functions. A decorated private method, getter or setter moves its function into the record, and `__build_record_private_method` leaves in its place a getter or setter that calls the function the decorators gave: a method becomes `get #m() { return H.privateMethod(state, i); }`, a getter calls `H.privateGet` and a setter `H.privateSet`. A private auto-accessor's getter and setter do the same. The function's `this` is the instance it is called on, but `super` would mean another class once the function is outside the class body, so `__note_element_check` refuses a decorated private method, getter or setter that uses `super`.

## An exported decorated class

The decorators may stand before `export` or after it, `@d export class C {}` or `export @d class C {}`, with or without `default`, and the two mean the same. Decorators on both sides are an error. The decorated class is a `let` that declares its state, `__jsn_decorated_N`, beside the class's name, so exporting the `let` as a declaration would export the state too. `parse_exported_decorated_class` in `ts-parse-decorators.zig` builds the class as a plain declaration instead, adds the export name, and leaves `export { C }` or `export { C as default }` in the parser's `pending_export`. `parse_module_item` in `ts-parser.zig` returns that export as the next module item, built by `build_pending_export`, before it reads on, so a module that ends with the class still exports it.

## The class's name inside its body

In TypeScript's output the class's name inside the body, in a method or a static field, means the decorated class, which a class decorator may have replaced. `parse_class` records every identifier reference it reads in the body with `build_nodes.begin_recording`, as enums do, and `__build_class_references` rewrites each reference to the class's name that no nearer scope declares into `__jsn_decorated_N.value`. A recording that an outer enum or namespace started keeps the records that are not rewritten, so it can still rewrite its own names.

## The helpers

`node:internal/typescript-decorators` does the work, as the proposal says:

- `prepare` makes the state: the evaluated decorators, a list of initializers and extra initializers for each element, and `value`, the decorated class.
- `superclass` takes the state, the superclass and the elements' decorators of a class with an `extends` and decorated elements, whose `extends B` becomes `extends H.superclass(state, H.checkSuperclass(B), [[logged], [double]])` while `prepare` gets an empty list. Its arguments are evaluated in order, so `B` is evaluated after the class's decorators and before the elements', as in the code tsc emits. `checkSuperclass` throws the TypeError of a superclass that is no constructor, which in tsc's code comes before the elements' decorators too. `superclass` keeps the elements' decorators in the state and returns the superclass.
- `decorate` decorates the elements in four passes, the static methods and accessors, the instance ones, the static fields and the instance fields, each decorator last first, then applies the class decorators and makes `Symbol.metadata` when it exists. A public method, getter, setter or accessor is read from the class or its prototype and defined again. `context.addInitializer` adds to the extra initializers of the element's kind.
- `initialize`, `startInstance`, `endInstance` and `finishClass` run the initializers and extra initializers at the points the diagram shows.
- `privateMethod`, `privateGet` and `privateSet` call a private element's decorated functions.

The helpers are an internal module, which a program cannot name. `parse_module_specifier` in `ts-parse-modules.zig` refuses every `node:internal/` specifier a TypeScript module's own code names, and `__compile_allows_typescript_import` lets a TypeScript module's static import of the helpers through, which only the parser writes.

## Decorated class expressions

A decorated class expression, `const C = @d class {}`, or a class expression with a decorated element, is built by `build_decorated_class_expression` in `ts-parse-decorators.zig` into the same `let` a declaration gets, inside an arrow function called where the class stands, which returns the class:

```js
const C = (() => {
    let __jsn_decorated_1 = H.prepare([d], []), C = (class C { ... }, __jsn_decorated_1.value);
    return C;
})();
```

An arrow function keeps the `this`, `arguments` and `super` of the code around it. `parse_decorated_class_expression` reads the decorators at an `@` where an expression starts, from `parse_primary_or_arrow` in `ts-parse-primary.zig`. The `let` needs a name: the class's own, or the one a declarator gives it, as ECMA-262's NamedEvaluation names an anonymous class that is the initializer of `let`, `const`, `var` or `using`. `note_class_name` in `ts-parse-statements.zig` notes the declarator's name in the parser's `class_context_name` when `@` or `class` starts its initializer, and `parse_class` takes it. A class that takes a declarator's name binds it in its body, as a class expression of that name would, so its references to the name read the decorated class, and parse_class records those references for a class expression with a name. A decorated anonymous class anywhere else, such as an argument, is refused, and so is `yield` or `await` in a class expression's decorators, which `check_expression_decorators` finds, since the arrow function cannot hold them.

## What jsn does not do yet

The parser refuses decorators on a default exported class with no name, `export default @d class {}`, which TypeScript names `default_1`, on an anonymous class expression that no declarator names, on `yield` and `await` in a class expression's decorators, on an element with a computed name or a number for a name, and on a decorated private method, getter or setter that uses `super`. A decorator before a constructor's parameter is TypeScript's experimental kind, which needs `experimentalDecorators`; jsn erases it, and does not read the experimental decorators at all.

## Where jsn differs from tsc

- A reference to the class's name in a computed key or in `extends` gives `undefined` where it would be a `ReferenceError`, since the name is a `let` that the class's state already declares.
- Assigning to the class's name inside its body assigns to `__jsn_decorated_N.value`.
- The static methods' extra initializers run at the end of `decorate`, before the static fields get their values, as tslib does.
- `Symbol.metadata` is set only when the runtime has `Symbol.metadata`.
