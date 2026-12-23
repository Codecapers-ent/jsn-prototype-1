# TypeScript examples

Small TypeScript programs that prove jsn compiles each TypeScript feature it supports. Each program prints what it computes with `console.log`, and the compiled executable must behave exactly like node running the same program. Node v26 runs a `.ts` file itself by erasing its types, and jsn reads it with its TypeScript parser, which erases them too.

## Layout

```
examples/typescript/
└── <feature>/                 One folder per TypeScript feature, such as type-annotations.
    └── <example>.ts           A program that uses the feature and prints what it computes.
```

Every `.ts` file in a feature folder, searched recursively, is an example, and the feature's smoke test, `scripts/test-typescript-<feature>.sh`, checks each one against node live: node v26 runs the example as an ES module (for enums, namespaces, import aliases, parameter properties, auto-accessors and decorators, which node v26 refuses, it runs the JavaScript the TypeScript compiler makes from the example, with [transpile-typescript.mjs](../../scripts/transpile-typescript.md)), jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails.

| Folder | Smoke test | What the examples cover |
| --- | --- | --- |
| `advanced-types` | [test-typescript-advanced-types.sh](../../scripts/test-typescript-advanced-types.md) | Conditional types with `infer`, also as the checked type of a conditional type, mapped types, template literal types and `unique symbol`. |
| `ambient-declarations` | [test-typescript-ambient-declarations.sh](../../scripts/test-typescript-ambient-declarations.md) | Ambient declarations: `declare` before variables, also with binding patterns, functions, classes, enums, namespaces and `global`. |
| `arrow-functions` | [test-typescript-arrow-functions.sh](../../scripts/test-typescript-arrow-functions.md) | Arrow functions with typed and optional parameters, return types and type parameters. |
| `auto-accessors` | [test-typescript-auto-accessors.sh](../../scripts/test-typescript-auto-accessors.md) | Auto-accessors, `accessor` class members, static or not, with any kind of name. |
| `decorators` | [test-typescript-decorators.sh](../../scripts/test-typescript-decorators.md) | Decorators on a class, a class expression and their methods, getters, setters, fields and accessors, public, private or static. |
| `jsx` | [test-typescript-jsx.sh](../../scripts/test-typescript-jsx.md) | JSX elements in `.tsx` files with attributes, children, components and the factory a `@jsx` comment names. |
| `class-fields` | [test-typescript-class-fields.sh](../../scripts/test-typescript-class-fields.md) | Type annotations on class fields, and the `?` and `!` after a field's name. |
| `class-modifiers` | [test-typescript-class-modifiers.sh](../../scripts/test-typescript-class-modifiers.md) | `public`, `private`, `protected`, `readonly`, `override`, `declare` and abstract classes and members. |
| `enums` | [test-typescript-enums.sh](../../scripts/test-typescript-enums.md) | Numeric, string and `const` enums, computed members, reverse mappings and enums declared again. |
| `generics` | [test-typescript-generics.sh](../../scripts/test-typescript-generics.md) | Type parameters on functions, methods and classes, `implements`, and generic types. |
| `index-signatures` | [test-typescript-index-signatures.sh](../../scripts/test-typescript-index-signatures.md) | Index signatures in classes, also `static` and `readonly`, interfaces and object types. |
| `import-aliases` | [test-typescript-import-aliases.sh](../../scripts/test-typescript-import-aliases.md) | Import aliases, `import a = A.B;`, at the top level and in namespaces, exported or not. |
| `interfaces-and-type-aliases` | [test-typescript-interfaces-and-type-aliases.sh](../../scripts/test-typescript-interfaces-and-type-aliases.md) | Interfaces and type aliases, generic or not, exported or not, with `get` and `set` accessor signatures. |
| `namespaces` | [test-typescript-namespaces.sh](../../scripts/test-typescript-namespaces.md) | Namespaces, nested and dotted, declared again, and added to functions, classes and enums. |
| `overloads` | [test-typescript-overloads.sh](../../scripts/test-typescript-overloads.md) | Overload signatures of functions, methods and constructors. |
| `parameter-properties` | [test-typescript-parameter-properties.sh](../../scripts/test-typescript-parameter-properties.md) | Constructor parameters with `public`, `private`, `protected`, `readonly` or `override`. |
| `parameters` | [test-typescript-parameters.sh](../../scripts/test-typescript-parameters.md) | Optional parameters, typed rest parameters and the `this` parameter. |
| `type-annotations` | [test-typescript-type-annotations.sh](../../scripts/test-typescript-type-annotations.md) | Type annotations on parameters, on variables and on what functions and methods return, also assertion signatures. |
| `type-arguments` | [test-typescript-type-arguments.sh](../../scripts/test-typescript-type-arguments.md) | Type arguments in calls, `new`, tagged templates and optional calls, and instantiation expressions. |
| `type-assertions` | [test-typescript-type-assertions.sh](../../scripts/test-typescript-type-assertions.md) | Type assertions with `as`, `as const` and `satisfies`, and the non-null assertion `!`. |
| `type-only-imports` | [test-typescript-type-only-imports.sh](../../scripts/test-typescript-type-only-imports.md) | `import type`, `export type { }` and `export { type X }`, which load nothing. |
| `types` | [test-typescript-types.sh](../../scripts/test-typescript-types.md) | The types an annotation holds: unions, literals, arrays, tuples, generic, object and function types. |
| `using` | [test-typescript-using.sh](../../scripts/test-typescript-using.md) | `using` and `await using` declarations, disposed when their block ends, and the errors they join. |

## Writing an example

Every example is a TypeScript module that `tsc --strict` accepts with no error, so it is valid TypeScript as well as a program jsn compiles. It uses only the TypeScript syntax that jsn's TypeScript parser reads, which [The TypeScript parser's grammar](../../docs/language.md#the-typescript-parsers-grammar) gives, and only the language and its built-in objects, and prints the same output on every run and every platform.

To check the examples of a feature against node, build jsn and run the feature's smoke test:

```sh
zig build
scripts/test-typescript-type-annotations.sh zig-out/bin/jsn
```

A new feature folder needs its own smoke test script with its `.md` file, copied from the type-annotations pair, and a row in the table above.
