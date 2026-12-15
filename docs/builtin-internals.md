# Built-in internals

Most built-ins are short Zig functions that follow the specification's steps. A few have data structures or behaviour that someone about to change them needs to know first. This doc covers those: the Map and Set tables, Proxy, typed arrays and buffers, Date and local time, number formatting and `inspect`. [regexp.md](regexp.md) covers regular expressions, and [garbage-collection.md](garbage-collection.md) covers how WeakMap, WeakSet, WeakRef and FinalizationRegistry are traced.

## How a built-in area is put together

Each area of built-ins is one file in `src/runtime/builtins` with an `install` function. `registry.zig` calls every area's `install` in an order where each finds the intrinsics it builds on: the fundamental objects first, constructors after `Function.prototype`, iterators after `%IteratorPrototype%`.

An area makes its functions with `define.zig`. A native body is a Zig function of the runtime and one `NativeCall` that returns `Thrown!Value`, so a throw is a Zig error. `define.zig` wraps it into a function with the compiled-function signature, so the runtime calls native and compiled functions the same way, and gives methods, getters, constants and constructors the attributes the specification gives built-ins.

An object class of its own, such as a Map's entries or a Date's time, goes in `object_layout.ObjectClass` with a layout struct after the four common object words. Its extra words may only be values, raw heap pointers or integers, so the collector needs no new tracing (see [garbage-collection.md](garbage-collection.md#objects)).

`registry.zig` lists the steps for adding an area.

## Well-known symbols

The well-known symbols are made once, when the runtime starts, and kept in `Runtime.symbols`, indexed by `runtime_state.WellKnownSymbol`. Adding one takes three lists kept in the same order: the enum in `runtime-state.zig`, its description in `realm.zig` (`Symbol.dispose`) and its property name on `Symbol` in `builtins/symbol.zig` (`dispose`). A comptime check in each file fails the build when the lengths differ. New symbols go at the end, after `unscopables`, which is also where node lists `dispose` and `asyncDispose` among `Symbol`'s properties.

## Error.isError

`Error.isError` in `builtins/error.zig` answers from the object class: every error object, from an error constructor, a subclass's `super` call or the runtime, is of class `error`, which is the specification's [[ErrorData]] slot. So an object made with `Object.create(Error.prototype)` is not one, an error whose prototype was changed still is, and a proxy of an error is not, as in the specification.

## SuppressedError

`SuppressedError` is in `builtins/error.zig`, made like the other error constructors but with the arguments `(error, suppressed, message)` and no options. Its `error` and `suppressed` properties are own, non-enumerable data properties, defined after `message`, so its own keys come out in node's order. `create_suppressed_error` makes one from Zig with V8's message, `An error was suppressed during disposal`, for `DisposableStack`.

## DisposableStack, AsyncDisposableStack and the iterator dispose methods

`builtins/disposable-stack.zig` holds `DisposableStack`, `AsyncDisposableStack`, `Iterator.prototype[Symbol.dispose]` and `AsyncIterator.prototype[Symbol.asyncDispose]`. The two constructors share their code: each method body is made at compile time from a `Flavor` (the object class, the name and the intrinsic prototype). A stack is an object of class `disposable_stack` or `async_disposable_stack` with two words: `resources`, an internal array of three values for each resource (a `resource_kind`, the value and the function to call), and `disposed`, 0 or 1.

- **Adding.** `use` reads the value's `[Symbol.dispose]` method once, when it is added, and keeps it, so changing the method later changes nothing. `null` and `undefined` add nothing. `adopt` keeps the value and its callback, `defer` only the callback. Each checks the receiver first, then whether the stack is disposed (a `ReferenceError` in V8's words), then the argument.
- **Disposing.** `dispose`, which is also `[Symbol.dispose]` (the same function, as in node), marks the stack disposed, takes the array and calls the resources from last to first: a `use` resource as `method.call(value)`, an `adopt` one as `callback(value)` and a `defer` one as `callback()`. When a call throws, disposing goes on, and each later error becomes a `SuppressedError` whose `error` is the new error and whose `suppressed` is what was thrown before, so the newest error is outermost. Disposing a disposed stack does nothing.
- **Moving.** `move` gives the array to a new stack whose prototype is always `%DisposableStack.prototype%`, even for a subclass, and leaves the old stack disposed without disposing of anything.
- **Messages.** A callback that is not callable gives V8's `x is not a function`, with the value written by `inspect.append_side_effect_free_string` (V8's NoSideEffectsToString: a string without quotes, `{}` as `#<Object>`, an array as `[object Array]`), not the quoted form other messages use.

**AsyncDisposableStack.** `use` reads `[Symbol.asyncDispose]` and, when the value has none, `[Symbol.dispose]`, kept as a `sync_method` resource: calling it gives a promise of `undefined`, or a rejected one when it throws, as the closure the specification makes does. `use(null)` and `use(undefined)` add a resource with no method, which only makes disposing await once at the end if nothing else awaited (the specification's needsAwait and hasAwaited). `disposeAsync`, also `[Symbol.asyncDispose]`, returns a promise and runs DisposeResources as a loop that can stop and pick up again: its progress (the promise, the resources, how many are left, the error so far and the two flags) is in an internal array, `continue_async_dispose` calls resources until one returns, then awaits that value with `PromiseResolve` and `perform_then`, and the fulfill and reject closures hold the array and call it again. So each await takes the same microtask turns as node's. A receiver that is not an `AsyncDisposableStack` rejects the promise rather than throwing. V8 says `already-disposed DisposableStack` for both kinds, and jsn copies it.

`Iterator.prototype[Symbol.dispose]` reads the iterator's `return` method and calls it with no arguments when there is one, then returns `undefined`. `AsyncIterator.prototype[Symbol.asyncDispose]` calls `return` with one `undefined` argument and returns a promise that fulfills with `undefined` once what `return` gave has settled. A `return` that is not callable gives V8's `'x' returned for property 'return' of object 'y' is not a function`.

## Map, Set, WeakMap and WeakSet

`collection-table.zig` holds the table behind all four, and `builtins/collections.zig` the constructors, prototypes, iterators, `Map.groupBy` and the ES2025 Set methods.

A collection object has four words after the common ones, and a fifth for the table:

| Word | Holds |
| --- | --- |
| `entries` | a value array of key and value pairs, in insertion order |
| `used` | the pairs written so far, deleted ones included |
| `size` | the live entries |
| `index` | a byte array cell holding the hash index, or 0 before the first entry |
| `active_iterators` | the iterators and `forEach` loops running over the collection |

A Set stores each value as a key and ignores the value half of the pair.

```mermaid
flowchart LR
    subgraph index["Hash index: u32 slots"]
        s0["0: free"]
        s1["1: entry 2"]
        s2["2: entry 0"]
        s3["3: entry 1, deleted"]
    end
    subgraph entries["Entries: key, value pairs in insertion order"]
        e0["0: 'a', 1"]
        e1["1: EMPTY, undefined"]
        e2["2: 'c', 3"]
    end
    s2 --> e0
    s3 --> e1
    s1 --> e2
```

**The index.** An open-addressing hash table with linear probing. Each slot is a `u32` holding an entry position plus one, or 0 when free. Its size is a power of two, at least 8, and at least four times the entries it was built for, so it stays under half full. `rebuild_index` makes a new one when an insert would take it past half full.

**Hashing.** Keys compare with SameValueZero, so the hash agrees with it: every NaN hashes the same, `-0` the same as `+0`, a string by its contents (`string.hash_of`), a BigInt by its number value, and anything else, objects and symbols included, by the bits of the value itself. That last rule uses the object's address, which works because the collector never moves a cell.

**Deleting.** `remove` writes the special EMPTY value over the key and `undefined` over the value, and leaves the index slot where it is. Probing walks past it, because the slot still points at a position, and `find` skips any position whose key is EMPTY. Iterators skip EMPTY keys too.

**Compacting.** When the entries array is full and more than half of the pairs written are deleted, `__reserve` drops the deleted pairs and rebuilds the index. It compacts only when `active_iterators` is 0, because an iterator holds a position in the entries array, and moving the pairs would make it skip or repeat entries.

**Iterators.** A Map or Set iterator holds the collection, a position and a kind (keys, values or entries). Creating one raises `active_iterators`, and it is lowered when `next` runs off the end. `forEach` and the Set methods that loop raise it for the length of the loop. Because iteration is by position, an entry added during iteration is seen, and one deleted before the iterator reaches it is not, as the specification asks.

An iterator that is never run to the end, for example one a `for...of` loop leaves with `break`, never lowers the count, because Map and Set iterators have no `return` method and nothing lowers it when the iterator is collected. From then on that collection's deleted pairs are never dropped: `__reserve` grows the entries array instead, and `clear` empties the pairs without resetting `used`. A collection used as a queue after such a loop keeps growing.

**`clear`.** Marks every pair EMPTY. When no iterator runs, it also resets `used` to 0 and empties the index; otherwise running iterators keep their position and see entries added later.

**The weak kinds.** WeakMap and WeakSet use the same table. The collector treats their entries as ephemerons and clears dead ones, as [garbage-collection.md](garbage-collection.md#weak-references-and-finalization) explains. The comment at the top of `builtins/collections.zig` still says the weak kinds hold their keys strongly because the collector has no ephemeron pass; that is out of date.

## Proxy

`proxy.zig` holds the Proxy exotic object and its thirteen internal methods, and `builtins/proxy-reflect.zig` the `Proxy` constructor, `Proxy.revocable` and `Reflect`.

A proxy object has two words after the common ones: `target` and `handler`. `create` copies the target's callable and constructor flags onto the proxy, so a proxy of a function can be called. Revoking sets both words to null.

`object.zig` and `function.zig` switch on the object class, and their `.proxy` cases call `proxy.zig`. Each internal method:

1. Calls `get_trap`, which throws a `TypeError` for a revoked proxy, reads the trap from the handler with an ordinary property get, and throws if it is neither callable nor `undefined` or `null`.
2. With no trap, does the same operation on the target, through `object.zig`, so a chain of proxies with no traps is a chain of Zig calls.
3. With a trap, calls it through `function.call` and checks the result against the target's invariants, as section 10.5 lists for each method. A broken invariant throws a `TypeError` naming the trap, with V8's message.

A call through a trap goes through `invoke_code` and its stack check, but forwarding to a target with no trap doesn't, so a very long chain of proxies with no traps is not covered by the checks in [stack-limits.md](stack-limits.md).

## ArrayBuffer, typed arrays and DataView

| File | What it does |
| --- | --- |
| `typed-array-buffer.zig` | The ArrayBuffer and SharedArrayBuffer layout, allocation, detaching and resizing. |
| `typed-array-elements.zig` | The twelve element types, their sizes, and the conversion between numbers and raw bytes in either byte order. |
| `typed-array-object.zig` | The typed array layout, bounds and length rules, and the integer-indexed exotic object's internal methods. |
| `builtins/typed-arrays.zig`, `builtins/typed-array-methods.zig` | The constructors, `%TypedArray%` and its prototype methods. |
| `builtins/data-view.zig` | DataView. |
| `builtins/atomics.zig` | Atomics. |

**Buffers.** A buffer object holds `data`, a byte array cell with the bytes after its 8-byte header, or 0 when the buffer is empty or detached; `byte_length`; `max_byte_length`; and flags for resizable, detached and shared. A buffer is limited to 4 GiB; a larger length throws `RangeError: Array buffer allocation failed`.

A resizable buffer allocates all `max_byte_length` bytes when it is created, so its data never moves and every view keeps one data address. `resize` only changes `byte_length`. Shrinking zeroes the bytes it drops, so growing again reads zeros, as the specification asks. Detaching (`transfer`) drops the data cell and sets both lengths to 0.

A program runs on one agent, so a SharedArrayBuffer is an ordinary buffer that is never detached and only grows, and Atomics operations are ordinary reads and writes. `Atomics.wait` can never be woken by another agent, and `notify` wakes only this agent's `waitAsync` waiters.

**Typed arrays.** A typed array holds its `buffer`, `byte_offset`, `array_length`, an element type and a length-tracking flag. A view made on a resizable buffer without a length tracks the buffer: its length is worked out from the buffer's current `byte_length` each time. `is_out_of_bounds` and `length_of` implement IsTypedArrayOutOfBounds and TypedArrayLength, so a view whose buffer shrank below it reads as length 0.

Elements are read and written as raw bits through `load_element_bits` and `store_element_bits`, in little-endian order, the order of both targets. `number_to_bits` and `bits_to_number` do NumericToRawBytes and RawBytesToNumeric, with modular integers for the integer types, clamping for `Uint8ClampedArray` and Float16 conversion. BigInt64 and BigUint64 store the 64-bit pattern the caller computed with `BigInt.asIntN` or `asUintN`. DataView uses the same functions with the byte order the call asks for.

The integer-indexed exotic object methods in `typed-array-object.zig` return null for a key that isn't a canonical numeric string, so `object.zig` falls back to the ordinary method for other keys.

## Date and local time

`builtins/date.zig` holds `Date`. A Date object is a wrapper whose primitive is its time value: milliseconds since 1970-01-01T00:00:00Z, or NaN. Time values are limited to 100,000,000 days either side of the epoch.

**Local time.** `local_offset_milliseconds` asks the platform for the offset of local time from UTC at a given moment, as [executables.md](executables.md#the-platform-interface) explains:

- Linux answers 0, so on Linux every Date method works in UTC, whatever the machine's time zone.
- macOS answers from `localtime_r`'s `tm_gmtoff`.
- Windows converts the moment with `SystemTimeToTzSpecificLocalTime`, which applies that year's daylight saving rules.

`local_time` adds the offset. `utc_time` goes the other way, which needs the offset at a moment not yet known, so it guesses with the offset at the local time read as UTC, then uses the offset at that guess. That gives the right answer except in the hour a daylight saving change skips or repeats.

**String forms.** `toString`, `toDateString`, `toTimeString` and `toUTCString` follow the specification's formats. The zone is written as `GMT+hhmm`. At offset 0 it adds ` (Coordinated Universal Time)`, as V8 does, but at any other offset it writes no zone name, where node writes one such as `(Australian Eastern Daylight Time)`. So `toString` differs from node's in any zone but UTC.

The `toLocale` methods have no locale data: they write node's `en-US` form for every locale, and read only the `timeZone` option (UTC and its aliases, otherwise local time), `hour12`, `weekday`, `year`, `month`, `day`, `hour`, `minute` and `second`.

**Parsing.** `Date.parse` and the constructor read the ISO format the specification defines with `parse_iso`, and otherwise the forms `toString` and `toUTCString` write, and similar ones, with `parse_legacy`. A date without a zone is local time, except an ISO date with no time, which is UTC, as the specification says.

## JSON.rawJSON

`JSON.rawJSON` and `JSON.isRawJSON` are in `builtins/json.zig`. `raw_json` checks its text with the same parser as `JSON.parse`: it must be one JSON primitive, a number, string, `true`, `false` or `null`, with no white space before or after it, so `{`, `[` and anything left over throw a `SyntaxError`. It makes a frozen object with no prototype and one property, `rawJSON`, of the object class `raw_json`, which is the specification's [[IsRawJSON]] slot, so `isRawJSON` reads the class and a look-alike object is not one. `serialize_property` writes such an object's `rawJSON` text as it is, at the step where it unwraps primitive wrappers, so a replacer or `toJSON` can return one. The object is frozen, so its `rawJSON` is still the text `raw_json` checked.

## Number formatting

`number-format.zig` converts numbers to strings and back, and `builtins/number-methods.zig` holds `toFixed`, `toExponential`, `toPrecision` and `toLocaleString`.

- **Number to string.** `shortest_digits` gets the fewest decimal digits that read back as the same number, with Zig's Ryu implementation in `std.fmt.float`. `format_number` lays them out as Number::toString says: plain digits when the decimal exponent is from -6 to 21, and exponent form outside that, so `1e21` and `1e-7` print with an exponent.
- **Other radixes.** `format_number_radix` follows V8's DoubleToRadixCString, writing fraction digits until the rest is shorter than half the distance to the next number, so `toString(2)` and the like give the same digits as node.
- **String to number.** `string_to_number` trims white space and line terminators, then reads the StringNumericLiteral grammar: `Infinity`, decimal literals checked by `is_decimal_literal` and read with `std.fmt.parseFloat`, and `0x`, `0o` and `0b` integers. Integers of any length round correctly to the nearest number, ties to even: past 64 bits, `__parse_integer_digits_wide` keeps the leading bits and a sticky bit for the rest.
- **`toFixed`, `toExponential`, `toPrecision`.** These need the exact decimal value of the number, not the shortest digits, so they compute with Zig's big integers: `round_scaled` gives round(number × 10^scale) exactly, ties rounding up, and the digits come from that.
- **`toLocaleString`.** No locale data: node's `en-US` form for every locale, with the options ignored. The integer digits are grouped in threes with `,`, there are at most three fraction digits, and infinity is `∞`.

## inspect

`inspect.zig` formats values the way node's `util.inspect` does with its default options. `console.log` uses it for every argument that isn't a string, the uncaught error report uses it, and error messages use it to name values.

The defaults are node's: depth 2, break length 80, compact 3, at most 100 array items and strings of at most 10,000 units. The functions follow node's own (`formatValue`, `formatRaw`, `reduceToSingleString`, `groupArrayElements` and so on), and keep node's names in their comments, so a difference from node can be traced to the matching step of node's code.

- **Cycles.** A `Context` keeps the objects being formatted. Meeting one again writes `[Circular *n]`, and the object it leads back to gets `<ref *n>` in front.
- **Layout.** Each object's entries are formatted first. `reduce_to_single_string` puts them on one line when they fit in the break length and the object is within the compact levels, and otherwise one per line. Arrays of more than six short items are laid out in aligned columns.
- **What it reads.** It reads own properties and the constructor name and `Symbol.toStringTag` through ordinary property gets, which can run getters on the prototype chain, so it can throw. It doesn't call getters of the value's own accessor properties; it writes `[Getter]`, `[Setter]` or `[Getter/Setter]` for them, as node does.
- **Errors.** An error prints its stack, then its enumerable keys, then, as node's `formatError` adds them, its own non-enumerable `cause` and `errors` (only when it is an array, as on an `AggregateError`). This follows node 24.22, the version CI compares with. Later node 24 releases also print a `SuppressedError`'s `error` and `suppressed`, so no example prints a `SuppressedError` object. `error_extra_keys` finds them, and `format_raw` counts them before it decides that an error with no keys prints as its stack alone.
- **Memory.** The text is built in memory from the runtime's system allocator, and running out of memory there ends the process.

Depth 2 keeps the recursion short, which is why `inspect` needs no stack check of its own.

## Tests

Each built-in area has a `<area>.test.zig` beside it that calls its native bodies through a test runtime, and `collection-table.test.zig`, `typed-array-*.test.zig` and `number-format.test.zig` test the files above directly. The examples in `examples/builtins` cover each area, and the smoke tests compare their output with node's.
