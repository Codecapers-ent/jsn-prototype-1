# JavaScript design flaws

jsn runs JavaScript as the specification defines it, so it keeps every quirk below, and the compatibility checks expect it to. A future mode is planned that fixes the known security and usability problems of JavaScript. [security.md](security.md) lists the security concerns. This doc lists the usability ones: behaviour that surprises people and causes bugs, each with the problem, an example of what JavaScript does today and a fix the new mode could make.

Many fixes can be compile errors, since jsn sees the whole program ahead of time. The others change what a built-in does at run time.

When work on jsn turns up another design flaw or weird behaviour that the new mode could fix, add it here as you find it (see [CLAUDE.md](../CLAUDE.md)).

## Equality and conversions

### Loose equality, `==` and `!=`

**Problem.** `==` converts its operands to a common type first, with rules few people remember: `"" == 0`, `"0" == false` and `[] == false` are all true, yet `null == 0` is false.

**Fix.** Make `==` and `!=` a compile error, except `x == null` and `x != null`, the one common idiom, which tests for `null` or `undefined`. Programs use `===` and `!==`.

### Implicit conversions in operators

**Problem.** Arithmetic and comparison operators convert whatever they get: `"5" * "2"` is `10` but `"5" + 2` is `"52"`, `[] + {}` is `"[object Object]"`, and `null >= 0` is true while `null > 0` and `null == 0` are false.

**Fix.** Throw a `TypeError` when `+` mixes a string with a non-string, when `-`, `*`, `/`, `%` and `**` get anything but numbers or BigInts, and when `<`, `>`, `<=` and `>=` compare values of different types. Template literals and `String(x)` stay the way to build strings.

### `NaN`

**Problem.** `NaN === NaN` is false, so `[NaN].indexOf(NaN)` is `-1` while `[NaN].includes(NaN)` is true. The global `isNaN("x")` converts its argument and says true, where `Number.isNaN("x")` says false.

**Fix.** Make the global `isNaN` and `isFinite` compile errors in favour of `Number.isNaN` and `Number.isFinite`, and warn at compile time about `=== NaN` and `!== NaN`, which are always false and true.

### `typeof null`

**Problem.** `typeof null` is `"object"`, a bug from the first version of JavaScript, so `typeof x === "object"` lets `null` through.

**Fix.** Make `typeof null` return `"null"`.

## Declarations and syntax

### `var`

**Problem.** `var` is scoped to the whole function, not the block, and is hoisted, so a variable can be read before its declaration as `undefined`, and closures made in a loop share one variable.

**Fix.** Make `var` a compile error. `let` and `const` cover every use.

### Automatic semicolon insertion

**Problem.** A line break ends a statement only sometimes. `return` followed by a line break returns `undefined`, and a line that starts with `(`, `[`, `/` or a template literal continues the line before it, so `a = b` followed by `(f)()` calls `b`. jsn's own examples have hit the `/` case.

**Fix.** Make a missing semicolon a compile error where the two parses differ: after `return`, `throw`, `break`, `continue` and `yield` followed by a line break and an expression, and before a line that starts with `(`, `[`, `/`, `+`, `-` or a template literal.

### `using` is a name and a keyword

**Problem.** `using` starts a declaration only when a name follows it on the same line, and is an ordinary name everywhere else, so `using x = f()` disposes of `x` when its block ends while `using\nx = f()` is the name `using` followed by an assignment to `x`, which disposes of nothing. `await using x = f()` declares, while `await using` alone awaits a variable named `using`, and `for (using of items)` binds a loop variable named `using`. A reader, and a parser looking one token ahead, cannot tell which until two tokens later. jsn reads all of these in `parse-statements.zig` and `ts-parse-statements.zig`, with the `await` case left in `pending_await_location`, as [using-declarations.md](using-declarations.md) explains.

**Fix.** Make `using` a reserved word, so it can never be a name, and refuse a line break between `using` and the name it binds.

### Implicit globals and `with`

**Problem.** Outside strict code, assigning to an undeclared name makes a global variable, and `with` makes what a name refers to depend on run-time values. Non-strict code also gets the global object as `this` in a plain call, ignores a write to a read-only property instead of throwing, and lets a word strict mode reserves be a name. ES modules are strict code, but a CommonJS module is non-strict code unless it says "use strict", and jsn runs it so, as node does ([strict-mode.md](strict-mode.md)), `with` included: every name in a `with` statement's body is looked up in its object at run time first (`lower_with_lookup` in `lower-references.zig`), so neither a reader nor the compiler can tell what the name means.

**Fix.** The stricter mode could compile every CommonJS module as strict mode code, as if it started with "use strict", and refuse the program where that changes what it does: an assignment to an undeclared name, a `delete` of a name, a reserved word used as a name, a `with` statement.

### `arguments`

**Problem.** `arguments` looks like an array but isn't one, and arrow functions take it from the function around them.

**Fix.** Make `arguments` a compile error in favour of rest parameters, `(...args)`.

## Numbers

### Floating point for everything

**Problem.** Every number is a 64-bit float, so `0.1 + 0.2` is `0.30000000000000004` and integers past 2^53 lose precision silently: `Number.MAX_SAFE_INTEGER + 2` is `9007199254740992`.

**Fix.** Throw a `RangeError` when integer arithmetic leaves the safe range, so programs switch to `BigInt` instead of getting a wrong answer. Decimal fractions need a decimal type, which JavaScript doesn't have yet.

### `parseInt`

**Problem.** `parseInt` converts its argument to a string first, so `parseInt(0.0000005)` is `5` (from `"5e-7"`), and it takes a radix as its second argument, so `[1, 2, 3].map(parseInt)` is `[1, NaN, NaN]`.

**Fix.** Throw a `TypeError` when `parseInt` gets something that isn't a string, and require the radix. `Number(text)` stays the strict way to parse.

### `Math.max()` and `Math.min()` with no arguments

**Problem.** They return `-Infinity` and `Infinity`, which then flow into later arithmetic without an error.

**Fix.** Throw a `RangeError` when they get no arguments.

## Arrays and strings

### `Array.prototype.sort` compares strings

**Problem.** With no compare function, `sort` converts the items to strings, so `[10, 9, 1].sort()` is `[1, 10, 9]`.

**Fix.** Sort numbers as numbers and BigInts as BigInts when every item is one, and throw a `TypeError` when the items are of mixed types and there is no compare function.

### Holes and `Array(n)`

**Problem.** `Array(3)` makes an array of three holes, which `map` and `forEach` skip, and `[, 1]` has a hole too, so `Array(3).map(() => 0)` is still three holes.

**Fix.** Make `Array(n)` fill the array with `undefined`, and make holes in array literals a compile error.

### String length counts UTF-16 units

**Problem.** `"😀".length` is `2`, and indexing or `slice` can cut a character in half.

**Fix.** Keep `length` for compatibility but make a compile-time warning point to `[...text].length` or `Intl.Segmenter` when a program uses `length` or index access on text it reads from outside. A full fix needs a new string API.

## Objects and classes

### Primitive wrapper objects

**Problem.** `new Number(1)`, `new String("")` and `new Boolean(false)` make objects, so `typeof new Number(1)` is `"object"` and `new Boolean(false)` is truthy.

**Fix.** Make `new Number`, `new String` and `new Boolean` a `TypeError`, as `new Symbol` and `new BigInt` already are. Calling them without `new` to convert stays.

### `Symbol.species`

**Problem.** Built-in methods such as `Array.prototype.map`, `Promise.prototype.then` and `ArrayBuffer.prototype.slice` read `this.constructor[Symbol.species]` to decide what to create, so a subclass or any object can make a built-in method construct and run code nobody expected. It also slows every call.

**Fix.** Ignore `Symbol.species`: built-in methods always make the base type (an `Array`, a `Promise`, an `ArrayBuffer`).

### `this` in functions

**Problem.** In a plain function, `this` depends on how it is called, so passing `obj.method` as a callback loses `obj`.

**Fix.** Warn at compile time when a method that uses `this` is read without being called, and suggest an arrow function or `bind`.

## Dates

### Months from zero

**Problem.** `new Date(2024, 0, 31)` is 31 January: months count from 0 while days count from 1, and `new Date(2024, 1, 31)` rolls over to 2 March without an error.

**Fix.** Throw a `RangeError` when a field is out of range. A new date API ([Temporal](https://tc39.es/proposal-temporal/)) is the full fix.

### Date-only strings are UTC

**Problem.** `new Date("2024-01-01")` is midnight UTC, but `new Date("2024-01-01T00:00")` is midnight local time, so the same day can print as the day before.

**Fix.** Make `Date` parse both forms the same way, as local time, or throw for a date-only string and require a time zone.

### Locale formatting ignores the locale

**Problem.** jsn's `Intl` and `toLocaleString` methods give English for every locale (see [scope.md](scope.md)), so a program that asks for another locale gets English formatting without an error.

**Fix.** Throw a `RangeError` for a locale jsn has no data for, instead of falling back silently.

## Numbers

### Intl rounds the same Number two ways

**Problem.** `Intl.NumberFormat` rounds a Number from its shortest digits, except with a `roundingIncrement` other than 1 or 5, where ICU starts from a fast approximation of the double. And `formatRange` always takes the exact digits. So `new Intl.NumberFormat("en", { roundingIncrement: 2 }).format(855669187053548.6)` gives `855,669,187,053,550`, while `formatRange` with the same Number as its start gives `855,669,187,053,548`.

**Fix.** Round every Number from its shortest digits, in `format`, `formatToParts`, `formatRange` and `PluralRules.select` alike.

### Durations joined by a colon after a unit's name

**Problem.** `Intl.DurationFormat` joins a numeric unit to the unit before it with `:`, even when that unit is written with its name, so `new Intl.DurationFormat("en", { style: "long", seconds: "numeric" }).format({ minutes: 2, seconds: 3 })` is `2 minutes:3`.

**Fix.** Join with `:` only between numeric units, and write a lone numeric unit with its name or as a list item.

### Ranges that look equal

**Problem.** `formatRange` writes one approximate value, as `~0`, when its bounds compare equal as doubles before rounding, so `formatRange(-0, 0)` with `signDisplay: "never"` is `~0`, but `formatRange("0", -0)` is `0–0`, because the string `"0"` is an integer to ICU and `-0` a double.

**Fix.** Decide on the rounded values alone, and treat a string and a Number with the same value the same way.

## Events

### An "error" event with no listener throws

**Problem.** An EventEmitter that emits `"error"` with no listener for it throws the error from `emit`, so an emitter that works while someone listens crashes the program when the listener is removed or was never added. A value that is not an `Error` becomes an `ERR_UNHANDLED_ERROR` with the value inside its message.

```js
import { EventEmitter } from "node:events"
new EventEmitter().emit("error", "lost") // throws: Unhandled error. ('lost')
```

**Fix.** Make a missing `"error"` listener a compile error where the compiler can see the emitter, and give every emitter a default listener that reports the error without ending the program.

## Modules

### Two module systems

**Problem.** Node.js has CommonJS and ES modules, and they meet with rules few people remember. `import` of a CommonJS module gives only the named exports a lexer guesses from its source, so `import { x } from "./a.cjs"` works when `a.cjs` writes `exports.x = 1` but not when it builds its exports in a loop. `require` of an ES module gives a namespace object with an extra `__esModule: true` when it has a default export, and code compiled from TypeScript reads `.default` or not by that flag. CommonJS code runs in non-strict mode and ES modules in strict mode. [module-formats.md](module-formats.md) explains how jsn follows each rule, and [strict-mode.md](strict-mode.md) how CommonJS code runs in non-strict mode.

**Fix.** Compile every module as an ES module, and turn `require("x")` with a literal into a static import at compile time, so a program gets one module system and every export is a real binding.

### A `.js` file's format comes from its folder or its syntax

**Problem.** Whether a `.js` file is CommonJS or an ES module depends on the `"type"` of the nearest `package.json`, and with none on whether its syntax looks like an ES module. Moving a file, or adding a `package.json` above it, changes what its code means: `this` at the top level, whether `require` exists, and strict mode.

**Fix.** Make a `.js` file with no `"type"` above it an ES module, and make a CommonJS file use `.cjs`.

### require with a computed specifier

**Problem.** `require(name)` with a name built at run time can load any file, so neither a reader nor a compiler can tell what the program runs. jsn finds such a module only when the program also names it with a literal, because it compiles only the files it can see.

**Fix.** Make `require` of anything but a string literal a compile error, and use a table of literal requires, or `import()` with literal specifiers, to choose between modules.

### module.findPackageJSON with no package.json above

**Problem.** `findPackageJSON` gives a path for every file, even when no package.json governs it: with none above the resolved file, node's `getNearestParentPackageJSON` gives a config that does not exist, whose path is the file's own, and `findPackageJSON` returns it, so a caller gets the path of a JavaScript file where it asked for a package.json. A bare specifier that starts with `#` is taken as a URL fragment and gives the `node_modules` folder itself, and an empty specifier is resolved as a package with no name. jsn gives the same answers, in `node-package-json.zig`, since programs compare them with node's.

**Fix.** Give `undefined` when no package.json governs the file, and refuse an empty specifier and one that starts with `#` with `ERR_INVALID_MODULE_SPECIFIER`.

## TypeScript

### Type assertions check nothing

**Problem.** `value as T`, `<T>value` and the non-null `value!` tell the type checker to trust the programmer, and TypeScript erases them, so nothing checks them when the program runs. `JSON.parse(text) as Point` gives an object of any form a `Point` type, and `map.get(key)!.name` throws a `TypeError` far from the cause when the key is missing. `value as unknown as T` turns any type into any other. jsn erases each assertion in `ts-parse-operators.zig` and `ts-parse-member-call.zig`, as TypeScript does.

**Fix.** Make `as` between unrelated types and `as unknown as` compile errors, and turn `!` into a check that throws at the assertion, with its location, when the value is `null` or `undefined`.

### `<T>` and `(a): T` read two ways

**Problem.** `<T>value` is a type assertion in a `.ts` file and an element in a `.tsx` file, so code changes meaning when the file is renamed. `<T>(a) => a` reads like an assertion until the `=>`. A `:` after `)` can start an arrow function's return type or end a conditional's consequent, so TypeScript tries both readings of `a ? (b): T => c : d`, and a reader has to as well. `ts-parse-operators.zig` and `ts-parse-primary.zig` resolve these with cover grammars, described in [The TypeScript parser's grammar](language.md#the-typescript-parsers-grammar).

**Fix.** Refuse `<T>value`, as node's type stripping already does, and require parentheses around an arrow function with a return type inside a conditional expression.

### Whether an import is erased depends on the tool

**Problem.** tsc erases an import whose bindings are only used as types, so the module it names is never loaded, unless `verbatimModuleSyntax` is set. node's type stripping and jsn keep the import, so the module loads and its side effects run. `import { type A } from "m"` is erased by tsc and kept by node, which loads `m` for nothing. So the same file runs a module's top-level code under one tool and not under another. jsn erases an import whose named bindings are all marked `type` in `__parse_import_declaration_clause` in `ts-parse-modules.zig`, and an import none of whose bindings is read as a value only when the module it names does not exist, where node fails and tsc's JavaScript runs (`__compile_erase_missing_imports` in `compiler.zig`), and keeps every other import.

**Fix.** Require `import type` for an import that brings in only types, and refuse an import whose bindings are only used as types, as `verbatimModuleSyntax` does, so every tool loads the same modules.

### `declare` checks nothing

**Problem.** `declare const x: number`, `declare function f(): void` and `declare class C {}` tell the type checker a value exists with a type, and emit nothing, so nothing checks that the value exists or has that type when the program runs. A wrong `declare` gives a `ReferenceError` or a `TypeError` far from the declaration. jsn reads and erases these in `ts-parse-ambient.zig`, as TypeScript does.

**Fix.** Allow `declare` only in `.d.ts` files, and check each ambient value against the global it names when the program starts.

### Numeric enums accept any number and map both ways

**Problem.** A numeric enum's object maps each name to its number and each number back to its name, so `Object.keys(E)` lists the numbers too, `E[5]` gives `undefined` for a number no member has, and a function that takes an `E` accepts any number, since the checker treats a numeric enum as a number. A member with no initializer counts on from the member before, so inserting a member renumbers every member after it, and a value stored or sent elsewhere changes meaning. A `const enum` is inlined by tsc but built as an object by tools that read one file at a time, as jsn and `transpileModule` do. jsn builds the object in `ts-parse-enums.zig`, as TypeScript emits it.

**Fix.** Require an initializer on every member, refuse a number that is no member's value where an enum is expected, and drop the reverse mapping, or use a union of string literals instead.

### Namespaces are a second module system

**Problem.** A namespace is a function that runs once and fills an object, from before ES modules. Declaring a namespace again adds to the same object, and one can add to a function, class or enum of the same name, so what a name holds depends on the order of declarations across the file. A name the body exports is read and written as a property of the object, so `x` inside a namespace means `N.x`, which a reader cannot tell from the code. jsn builds this in `ts-parse-namespaces.zig`, as TypeScript emits it.

**Fix.** Refuse namespaces that hold code, which `erasableSyntaxOnly` already does, and use ES modules instead.

### Parameter properties hide fields

**Problem.** `constructor(private x: number)` declares a field and sets it from the parameter, so the class body does not list all the fields, and the field is set after `super(...)` but before the rest of the constructor runs, in an order the code does not show. A modifier word followed by something other than a name, as in `constructor(readonly: boolean)`, is the parameter's name instead. jsn builds the fields and the assignments in `ts-parse-parameter-properties.zig`, as TypeScript emits them.

**Fix.** Refuse parameter properties, as `erasableSyntaxOnly` does, and declare each field in the class body.

### `<` is both a comparison and the start of type arguments

**Problem.** After an expression, `<` can be the less-than operator or the start of type arguments, so the same text means different things in JavaScript and TypeScript. `f < a, b > (c)` is two comparisons in JavaScript and a call of `f` with type arguments in TypeScript, and `a < b >\nc` is a comparison in JavaScript but `a<b>` followed by `c` in TypeScript. TypeScript decides by trying to read types up to a `>` and looking at the token after it, so whether a `<` is an operator depends on tokens far to its right. jsn decides the same way in `is_type_arguments_ahead` in `src/lib/ts-parse-type-arguments.zig`, which looks ahead through the tokens rather than trying to read types, and can refuse a program TypeScript reads as comparisons.

**Fix.** Mark type arguments in an expression so they cannot be read as comparisons, for instance by requiring `::<` as Rust does, or refuse a `<` that could be read either way and make the program add brackets.

### Auto-accessors hide a field behind a made-up name

**Problem.** `accessor x = 1` declares a getter and a setter and a private field that holds the value, so the class has a field its source never names. TypeScript names it `#x_accessor_storage`, or `#x_1_accessor_storage` when that name is taken, and `#_a_accessor_storage` for a name such as `"k"` or `5`, so the name an error message shows depends on what else the file declares. A static one reads its field through the class's name, so a subclass reaches the parent's field, but a class expression with no name needs a variable TypeScript adds. A computed name, `accessor [key()]`, needs a variable too, since the getter and the setter would each run it. `accessor` followed by no name on its line is the element's own name. jsn builds the field, the getter and the setter in `ts-parse-auto-accessors.zig`, as TypeScript emits them, and refuses the computed and the unnamed static cases.

**Fix.** Keep the ECMAScript decorators proposal's auto-accessors, whose storage has no name a program can reach, and refuse a computed name that is not a literal.

### Import aliases are kept or dropped by how they are used

**Problem.** `import a = A.B;` makes a variable that holds `A.B`, but tsc emits it only when the program reads `a` as a value. An alias that only types use disappears, so `import a = NotAValue.B;` works while `a` names a type and throws a `ReferenceError` once a line reads it as a value. `import a = require("m")` looks the same and loads a CommonJS module instead. `export import a = A.B;` inside a namespace sets a property of the namespace's object, so the alias is a variable in one place and a property in another. jsn builds every alias into `var a = A.B;` in `ts-parse-import-aliases.zig`, whether or not a value reads it, and refuses `require`.

**Fix.** Refuse import aliases, as `erasableSyntaxOnly` does, and use `const a = A.B;` for a value and `type a = A.B;` for a type.

### `asserts`, `get` and `set` change meaning with the token after them

**Problem.** `asserts` is a type's name in `(): asserts` and starts an assertion signature in `(): asserts value`, and a line break between the two turns the signature back into a type's name. In an interface, `get(): number` is a method named `get` and `get size(): number` is an accessor signature, and `get: number` is a property. A reader has to look past the word to know which one it is. jsn decides as TypeScript does, in `parse_return_type` and `__parse_type_member_is_accessor` in `ts-parse-types.zig`.

**Fix.** Make these words reserved in types, so `asserts`, `get` and `set` always mean the same thing there.

### Decorators have two meanings and run in a hard order

**Problem.** `@d` before a class means one thing with TypeScript's `experimentalDecorators` and another without it: the experimental kind gets the prototype and a property descriptor, may stand before a parameter and runs its decorators in another order, while ECMAScript's decorators get the value and a context object. The same file runs differently by a compiler option. ECMAScript's own decorators run in four passes, static methods first and instance fields last, each element's decorators last first, the class's last of all, and a decorator's `addInitializer` runs its function at one of four points that depend on the element's kind and staticness. Inside the body, the class's own name means the class a class decorator returned, not the class the source wrote. jsn reads only ECMAScript's decorators, erases a parameter's decorators, builds the class in `ts-parse-decorators.zig` and decorates it in `src/runtime/builtins/node-typescript-decorators.zig`, as [typescript-decorators.md](typescript-decorators.md) explains.

**Fix.** Refuse the experimental decorators and parameter decorators, and refuse a class decorator that returns another class, so the class's name keeps one meaning.

### JSX changes what `<` and whitespace mean by the file's extension

**Problem.** In a `.ts` file `<T>value` is a type assertion and `<T>(value: T) => value` a generic arrow function; in a `.tsx` file both start a JSX element, so the same text parses differently by the file's name, and a generic arrow function needs `<T,>` there. Inside an element, whitespace follows its own rule: text loses the whitespace at each line's ends and lines join with one space, but whitespace on one line stays, so `<b>a</b> {x}` keeps the space and the same on two lines loses it. A comment like `/** @jsx h */` also changes which function every element calls. jsn reads JSX in `ts-parse-jsx.zig` as TypeScript does, as [typescript-jsx.md](typescript-jsx.md) explains.

**Fix.** Refuse type assertions with `<` everywhere, keep whitespace in text exactly as written, and take the factory from an import rather than a comment.

### Date arithmetic with months is not reversible

**Problem.** Adding a month keeps the day in the month by moving it to the month's last day, so `2024-01-31` plus one month is `2024-02-29`, and taking that month away again gives `2024-01-29`, not the date it started from. `until` counts months the same way, so the difference of two dates, added back to the first, may not reach the second, and a rounding to months depends on how long the months near the end are. The default `overflow: "constrain"` does this silently; only `"reject"` throws. jsn follows Temporal in `src/runtime/temporal-calendar.zig`, as [temporal.md](temporal.md#plaindate) explains.

**Fix.** Make `overflow: "reject"` the default for date arithmetic, so a date that does not exist is an error the program handles rather than a quiet change of day.

### `util.aborted` forgets its listener when the resource is collected

**Problem.** `util.aborted(signal, resource)` holds the listener that settles its promise only as long as `resource` lives (node's `kWeakHandler`), so when nothing else keeps the resource, a collection before the abort drops the listener and the promise never settles. Whether a program's `.then` runs then depends on when the collector happens to run: `examples/node/globals/abort-composite.js` passed a bare `{}` and lost its line under the stress build. jsn does what node does, in `node-abort.zig` and `node-event-target.zig`.

**Fix.** Settle the promise with a rejection, or warn, when the resource is collected before the signal aborts, so a lost listener shows rather than leaving a promise that waits for ever.
