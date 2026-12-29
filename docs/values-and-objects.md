# Values, strings and objects

This doc explains the core of the runtime that every other part builds on: how a value is stored, how values convert and combine under the operators, how strings, symbols and BigInts are kept, and how objects, arrays and functions work. It is for someone about to change one of these files. [runtime.md](runtime.md) gives the overview, [garbage-collection.md](garbage-collection.md) explains the heap cells these values live in, and [builtin-internals.md](builtin-internals.md) explains the built-in objects made from them.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/runtime/value.zig` | The NaN-boxed value: its tags, the special values, and the tests and conversions between words and values. |
| `src/runtime/conversions.zig` | The type conversions of ECMA-262 section 7.1 and SameValue and SameValueZero. |
| `src/runtime/operators.zig` | The operators of section 13 on values: arithmetic, shifts, bitwise operators, `typeof`, equality, comparison, `instanceof` and `in`. |
| `src/runtime/string.zig` | String cells, ropes, WTF-8 in and out, hashing, comparing and the array-index test. |
| `src/runtime/intern.zig` | The intern table: one string cell for each distinct property name. |
| `src/runtime/unicode-case.zig`, `unicode-case-tables.zig` | Case mapping for `toUpperCase` and `toLowerCase`, and case folding for the RegExp engine. |
| `src/runtime/unicode-normalization.zig` | The tables behind `String.prototype.normalize`. |
| `src/runtime/unicode-segmentation.zig`, `unicode-segmentation-table.zig` | Grapheme, word and sentence boundaries for `Intl.Segmenter`. |
| `src/runtime/unicode-properties.zig` | The code point ranges of the Unicode properties RegExp's `\p{...}` names. |
| `src/runtime/symbol.zig` | Symbol cells. |
| `src/runtime/bigint.zig` | BigInt cells and their arithmetic. |
| `src/runtime/object-layout.zig` | The layout of every object class and the flags of the object header. |
| `src/runtime/object.zig` | Property keys and descriptors and the essential internal methods, with the switch to each exotic class. |
| `src/runtime/property-table.zig` | The table of an object's own properties. |
| `src/runtime/value-array.zig` | Value arrays, the cells behind dense elements, bound arguments, reactions and key lists. |
| `src/runtime/array.zig` | Array exotic objects: `length` and the dense elements. |
| `src/runtime/function.zig` | Function objects, `[[Call]]`, `[[Construct]]`, bound functions and classes. |
| `src/runtime/errors.zig` | Making and throwing the runtime's own errors, and the `stack` text. |
| `src/runtime/test-runtime.zig` | The harness the runtime's unit tests use to make a runtime and call built-ins. |

## Values

A value is a `u64`. A word whose top 16 bits are `0xFFFA` to `0xFFFE` is tagged: a special value, a string, a symbol, a BigInt or an object, with a payload in the low 48 bits, which is a special value's number or a cell's address. Every other word is an f64. [runtime.md](runtime.md#values) has the table. The tags and the special payloads are part of the runtime ABI, so compiled code tests and makes values with plain 64-bit compares and loads, and `value.zig` asserts what the ABI fixes.

- **Numbers.** Every number is an f64, with no small-integer form. Any NaN a computation makes is stored as the one canonical NaN, because a NaN with other payload bits could look like a tag.
- **Special values.** `undefined`, `null`, `false` and `true`, and two that never reach JavaScript: the empty value, which marks a binding in its temporal dead zone, a hole in an array, a deleted property table key and a finished iterator step, and the exception value, which a function returns when it throws.

## Conversions

`conversions.zig` implements the abstract operations every operator, property access and built-in converts through: ToPrimitive, ToBoolean, ToNumber, ToNumeric, ToString, ToObject, ToPropertyKey, ToIntegerOrInfinity, ToInt32, ToUint32, ToLength, LengthOfArrayLike, SameValue and SameValueZero.

- **ToPrimitive** calls `Symbol.toPrimitive` when the object has one, then `valueOf` and `toString` in the order the hint gives.
- **ToNumber** returns a number at once and takes a slow path for everything else. A string is read as a StringNumericLiteral, with `0x`, `0o` and `0b` prefixes and surrounding white space.
- **ToString** of a number goes through the shortest round-trip formatting that [builtin-internals.md](builtin-internals.md#number-formatting) explains.
- **ToPropertyKey** normalizes a key: a number that is an array index, from 0 to 2^32 - 2, stays a number; a string that is the canonical form of one becomes that number; any other string becomes its interned string; a symbol stays as it is. Every property table and every internal method takes a normalized key, so two keys are the same key exactly when their words are equal.
- **ToObject** wraps a primitive in a Boolean, Number, String, Symbol or BigInt object. A String wrapper gets its own read-only `length`.

## Operators

`operators.zig` implements the operators on values, as section 13 writes them. Compiled code has no inline arithmetic: every operator is a call to a runtime function such as `jsn_add`, which calls these, as [code-generation.md](code-generation.md#calls-and-operators) explains.

- **`+`** converts both operands with ToPrimitive and concatenates when either is a string. Otherwise it adds numerically.
- **Numeric operators.** `numeric` runs ToNumeric on both operands, then the Number operation, or the BigInt one when both are BigInts. A BigInt mixed with a number throws V8's `TypeError`. `%` keeps the dividend's sign as C's `fmod` does, and `**` differs from C's `pow` for a NaN exponent and for a base of 1 or -1 with an infinite exponent, as Number::exponentiate does.
- **Equality.** `strictly_equal` compares two numbers as f64s, so `NaN !== NaN` and `0 === -0`, then equal words, then strings by their units and BigInts by value. `loosely_equal` follows IsLooselyEqual, converting strings to numbers or BigInts and objects to primitives.
- **Comparison.** `less_than` follows IsLessThan with its LeftFirst flag, so the operands convert in the order the source wrote them. Strings compare by code unit.
- **`instanceof`** calls `Symbol.hasInstance` when the target has one, and otherwise walks the value's prototype chain looking for the constructor's `prototype`. A bound function asks its target.
- **`typeof`** returns one of the interned names, `"function"` for anything callable.

## Strings

A string is a sequence of UTF-16 code units. A string value points to one of two cells.

- **Flat cells.** The header, the length, the hash, then the units, one byte each when every unit is below 256 and two bytes each otherwise. `string_from_utf16` stores the narrow form whenever it fits.
- **Ropes.** `concat` copies a result shorter than 24 units into a new flat cell, and joins anything longer as a rope cell holding the two halves. `flat_of` flattens a rope the first time its units are read: it copies the units into one new flat cell, walking the halves with an explicit stack so a deep rope takes no native recursion, then keeps the flat cell in the rope's left half and the empty value in its right. So a string built one piece at a time costs linear time, and a rope is read at most once.
- **Length.** A string may hold at most 2^29 - 24 units, V8's limit, so a runaway concatenation throws a `RangeError` rather than run out of memory.
- **Hashing.** `hash_of` computes FNV-1a over both bytes of each unit once and keeps it in the flat cell, so a string hashes the same stored narrow or wide.
- **WTF-8.** String constants in compiled code are WTF-8, UTF-8 that also encodes lone surrogates, so every JavaScript string can be a constant. Output goes out as UTF-8 with each lone surrogate replaced by U+FFFD, or as WTF-8 where it stays inside the runtime.
- **Array indexes.** `array_index_of` says whether a string is the canonical form of an array index, `"0"` to `"4294967294"` with no leading zero, which is how ToPropertyKey normalizes keys.

### The intern table

The intern table keeps one string cell for each distinct property name, so a property lookup compares keys by address. It is an open-addressing table of cell addresses in the runtime's own memory, probed linearly by the string's hash. It grows to twice its size when it is half full, or rebuilds at the same size when most of its entries are removed ones. An interned cell has the interned bit in its header. The table holds its strings weakly: before the sweep, the collector removes every interned string nothing else reached, as [garbage-collection.md](garbage-collection.md) explains.

### Unicode tables

- **Case.** `unicode-case.zig` maps case for `toUpperCase` and `toLowerCase`, with the full mappings that turn one code point into up to three and the Final_Sigma rule for capital sigma, and gives the RegExp engine its Canonicalize. `scripts/gen-unicode-case.mjs` generates its tables into `unicode-case-tables.zig`.
- **Normalization.** `unicode-normalization.zig` holds tables made by running node's `normalize` on every code point: canonical and compatibility decompositions, the combining classes as ranks that keep their order, and the primary composites. The algorithm is in `string-methods.zig`: full decomposition, canonical ordering, then canonical composition for NFC and NFKC. Hangul syllables are computed rather than listed. The file's header names node v22 as the source of the tables, while the other Unicode tables come from node v24.22.3, and both give Unicode 17.0.
- **Segmentation.** `unicode-segmentation.zig` finds grapheme, word and sentence boundaries for `Intl.Segmenter`, over the break properties in `unicode-segmentation-table.zig`, which `scripts/gen-unicode-segmentation.mjs` generates from ICU's data. [intl.md](intl.md#segmenter) explains it.
- **Properties.** `unicode-properties.zig`, generated by `scripts/gen-unicode-properties.mjs`, lists the ranges of every property RegExp's `\p{...}` accepts. [regexp.md](regexp.md) explains how the engine uses them.

## Symbols

A symbol cell holds its description and a hash fixed when it is made, from a 64-bit linear congruential sequence the realm seeds, so property tables can index symbol keys. `Symbol.for` keeps its registry in the runtime state. The well-known symbols are made once at startup.

## BigInts

A BigInt cell holds its sign and its magnitude as little-endian 64-bit limbs, the layout of `std.math.big.int.Const`, so each operation reads its operands in place. It computes into scratch memory with `std.math.big.int` and copies the normalized result into a new cell. A result may have at most 2^24 limbs, 2^30 bits, and a larger one throws `RangeError: Maximum BigInt size exceeded`, checked before the work starts for `**` and shifts. `toString` converts with any radix from 2 to 36. `BigInt.asIntN` and `asUintN` are in `builtins/bigint-methods.zig`.

## Objects

Every object starts with four words: a header, its prototype, its property table and its elements. `object-layout.zig` gives each object class a layout struct that adds words after them, and `ObjectClass` names the 65 classes, from `ordinary`, `array`, `function` and `error` to `promise`, `generator`, `proxy`, `map`, `date`, `typed_array`, `timeout`, `disposable_stack` and the iterators.

The header holds the class and the flags:

| Flag | Meaning |
| --- | --- |
| `extensible` | New properties can be added. |
| `callable`, `constructor` | The object has `[[Call]]` or `[[Construct]]`. |
| `class_constructor`, `derived` | A class constructor, which throws without `new`, and one that gets `this` from `super()`. |
| `dense_elements` | An array keeps its elements in its value array. |
| `length_read_only` | An array's `length` isn't writable. |

The words a class adds must be values, raw heap pointers or integers, so the collector traces them conservatively with no code of its own. A class that holds anything else, such as a coroutine, adds its tracing to `trace_object` and its clean-up to `finalize_object`.

### The property table

`property-table.zig` stores an object's own properties in insertion order, in one heap cell: the counts, then four words per property, which are the key, the value or getter, the setter and the attributes (`writable`, `enumerable`, `configurable`, `accessor`).

- **Lookup.** A table of up to 8 entries is searched linearly. A larger table adds an open-addressing index after the entries, a power of two at least twice the capacity, probed linearly from the key's hash. An index key hashes by multiplying its word with a 64-bit constant.
- **Growth.** A table starts with room for 4 entries. When it is full, it is rebuilt into a new cell with room for twice its live entries, so deleted entries go away at the rebuild.
- **Deleting.** A deleted entry keeps its place with the empty value as its key until the next rebuild, so the order of the others holds.

### Internal methods

`object.zig` implements the eleven essential internal methods, from `[[GetPrototypeOf]]` to `[[OwnPropertyKeys]]`, with the ordinary algorithms of section 10.1. Each method switches on the object's class and calls the exotic version for arrays (`array.zig`), String wrappers (in `object.zig`), module namespaces (`module-namespace.zig`), typed arrays and proxies. A new exotic class adds a case to the switch of each method it overrides. Arguments objects are ordinary objects of their own class, because a module's code is strict and its arguments objects are never mapped. Two objects override `[[SetPrototypeOf]]` or `[[PreventExtensions]]` without a class of their own: `Object.prototype` is an immutable prototype exotic object, so `set_prototype_of` refuses any other prototype for it, and a typed array whose length can change (one that tracks its buffer, or any view of a resizable buffer that isn't shared) refuses `prevent_extensions`, which makes `Object.freeze`, `seal` and `preventExtensions` throw for it. `function.prototype_from_constructor` calls `check_function_realm`, jsn's GetFunctionRealm: with one realm it only throws the TypeError for a revoked proxy reached through proxies and bound functions.

### Arrays

An array keeps its length in its own word and its elements in a value array, with the empty value for holes, while every element is a plain writable, enumerable and configurable data property.

- **Going sparse.** Defining an element with other attributes or an accessor, or writing an index more than 1024 past the elements' capacity, moves every element into the property table as an index key and clears `dense_elements`. The ordinary algorithms then handle them, and the array never goes back. Setting the length, as `a.length = n` and `new Array(n)` do, moves them only past `dense_length_max`, 100,000, the largest V8 keeps fast elements for in `new Array(n)`: below it the new length is holes in the value array.
- **Filling holes.** `set_element_fast` writes a hole in place when the array is extensible and neither `Array.prototype` nor `Object.prototype` has the index, which is what OrdinarySet then does: it finds no property to call or refuse and defines the element with the default attributes. So `new Array(10000).fill(7)` writes 10,000 elements, where it added 10,000 index keys to the property table before, about 30 times slower on a debug build.
- **length.** Setting `length` follows ArraySetLength: it truncates the elements, stops at the first element it can't delete, and makes `length` read-only when asked.
- **Value arrays.** `value-array.zig` cells hold a capacity and that many values. The owner keeps the count in use, and the unused values stay `undefined` because the collector traces up to the capacity.

## Functions

A function object of compiled code holds its code address, its `FunctionInfo`, the environment it captured and its home object. A native built-in holds a Zig function with the compiled-function signature and no info. [runtime-abi.md](runtime-abi.md#the-function-signature) gives the signature.

- **Making a closure.** `create_function` gives the function the prototype of its kind and defines `length` and `name`. A normal function also gets a `prototype` object whose `constructor` is the function, and a generator or async generator gets a `prototype` that inherits from the generator prototype.
- **Calling.** `call_function` throws for a class constructor, starts a coroutine object for a generator, an async function or an async generator, as [async.md](async.md) explains, and runs any other code directly through `invoke_code`, which first checks the stack depth.
- **Constructing.** `construct_function` lets a native constructor make its own object from `new.target`. A derived class constructor starts with `this` empty, gets it from `super()`, and throws if it returns without calling `super()`. `super_construct` makes the object for compiled `super(...)`, which then binds `this` and defines the fields with `initialize_fields`; `super_call` does both at once for `default_class_constructor`. Any other constructor gets a new object from `new.target`'s `prototype`, runs the class's field initializer on it, and returns it unless its code returns an object.
- **Bound functions** have a class of their own with the target, `this` and the bound arguments, which are joined with each call's arguments. Constructing one passes the target as `new.target` when `new.target` was the bound function.
- **Classes.** `create_class` makes the class's prototype object, inheriting from the parent's prototype, and its constructor, inheriting from the parent, links the two and names the constructor after the class. A class with no constructor of its own gets `default_class_constructor`, which makes the object from `new.target` for a base class and passes the arguments to `super()` for a derived one.
- **Limits.** A call passes at most 65535 × 16 arguments, so spreading a huge array throws a `RangeError` as in V8.

## Errors

`errors.zig` makes the errors the runtime throws itself, with V8's messages wherever the runtime knows enough to build them, such as `Cannot read properties of undefined (reading 'x')`. A message is built in the runtime's own memory, a key or a value at a time, then thrown. `throw_property_of_nullish` runs before the key is converted, since a read or write of a property of null or undefined throws before ToPropertyKey, so it names the key as V8's NoSideEffectsToMaybeString does (`inspect.append_side_effect_free_maybe_string`): a string, number, symbol or other primitive is named, and an object, whose conversion could run code, leaves the `(reading '…')` or `(setting '…')` part out.

An error object gets an own, non-enumerable `message` and a `stack` accessor, as V8 has it. The first read of `stack` builds the text, `Error.prototype.toString`'s text at that moment followed by the line `    at <anonymous>`, and keeps it as a data property. The runtime keeps no source positions at run time, so every stack has that one frame line. `Error.stackTraceLimit` counts as V8 counts it, read without calling user code when the error is made (`stack_capture` in `errors.zig`): below 1, NaN included, the stack is the first line alone, through the `error_stack_header_getter` intrinsic; a limit that is missing, an accessor or not a number leaves an own `stack` that is undefined; and the limit when the error was made counts, not the limit when `stack` is read. `console.log` and the `Uncaught` report print it. `Error.captureStackTrace` gives any object the same accessor.

## Changing it

- **A new object class.** Add it to `ObjectClass` with a layout struct, keep its words to values, raw heap pointers and integers, and add a case to each internal method it overrides.
- **A new kind of property key.** Every table and method assumes normalized keys compare by word, so a new kind must normalize the same way.
- **A stale comment.** `operators.zig` says the runtime ABI calls it through `abi-operators.zig`, a file that no longer exists: the exports are in `exports.zig`.

## Tests

Each file here has unit tests in the file of the same name ending in `.test.zig`. `test-runtime.zig` makes a whole runtime with its realm on the host, finds a built-in by its dotted path such as `"Array.prototype.map"`, and calls or constructs it, so a test can run a built-in as a program would. The examples in `examples/language/` and `examples/builtins/` run in the smoke tests and must match node. [testing.md](testing.md) explains each kind of test.
