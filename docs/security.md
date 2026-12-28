# Security concerns

jsn supports these features because they are part of JavaScript and the compatibility checks expect them. Each one has a known security downside. A stricter security mode is planned that turns off or narrows everything on this list, so each entry says what the feature is, why it is a risk, where jsn implements it and what that mode could do about it.

When work on jsn turns up a new security concern, add it here as it is found (see [CLAUDE.md](../CLAUDE.md)).

Code that runs from a string at run time (`eval`, the `Function` constructors) is not on this list because jsn never supports it at all; [scope.md](scope.md) and [CLAUDE.md](../CLAUDE.md) explain why.

## `__proto__`

**What it is.** The `Object.prototype.__proto__` accessor reads and sets an object's prototype, and `__proto__: value` in an object literal sets the new object's prototype.

**Why it is a risk.** It is the most common route for prototype pollution. Code that copies keys from untrusted data, such as parsed JSON, into an object with `target[key] = value` can be fed the key `__proto__` and end up changing `Object.prototype`, which every object in the program inherits from. That can change how unrelated code behaves, including checks like `if (options.isAdmin)`.

**Where it is.** The accessor is in `src/runtime/builtins/object.zig` (`proto_getter`, `proto_setter`). The object literal form is lowered by the compiler (`src/lib/lower-expressions.zig`).

**What a stricter mode could do.** Leave the accessor off `Object.prototype`, so `obj["__proto__"] = x` makes an ordinary property, and make the object literal form a compile error. `Object.getPrototypeOf` and `Object.setPrototypeOf` stay, since code has to name them on purpose.

## `__defineGetter__`, `__defineSetter__`, `__lookupGetter__` and `__lookupSetter__`

**What it is.** Legacy `Object.prototype` methods that define or read accessors, older forms of `Object.defineProperty` and `Object.getOwnPropertyDescriptor`.

**Why it is a risk.** Every object inherits them, so code that calls a method by a name taken from untrusted input can be steered into defining a getter or setter on an object it did not mean to change. They are rarely used in new code, so they mostly add reach for an attacker.

**Where it is.** `src/runtime/builtins/object.zig` (`define_getter_method`, `define_setter_method`, `lookup_getter_method`, `lookup_setter_method`).

**What a stricter mode could do.** Leave all four off `Object.prototype`.

## `SharedArrayBuffer` and `Atomics`

**What it is.** Memory that several threads (agents) can share, and atomic operations on it.

**Why it is a risk.** Shared memory with a thread that counts in a loop makes a very precise timer, which is what Spectre-style timing attacks need to read memory they should not see. Browsers only offer it on isolated pages for that reason. In a jsn program the threads of [`jsn:threads`](threads.md#shared-memory) can share one, so a program that runs code it doesn't trust should give it no threads. A `Worker` is a process of its own and shares none.

**Where it is.** `src/runtime/typed-array-buffer.zig`, `src/runtime/builtins/typed-arrays.zig` and `src/runtime/builtins/atomics.zig`; [builtin-internals.md](builtin-internals.md) explains them.

**What a stricter mode could do.** Leave `SharedArrayBuffer` and `Atomics` off the global object, or keep them only while the program has no other agents.

## `WeakRef` and `FinalizationRegistry`

**What it is.** A reference that does not keep its target alive, and callbacks that run after an object has been collected.

**Why it is a risk.** What these return depends on when the garbage collector runs, so the same program can behave differently from run to run. That makes bugs hard to reproduce, and code that leaks the timing of collection can reveal how much memory other parts of the program use.

**Where it is.** `src/runtime/builtins/collections.zig` and the weak pass of the collector in `src/runtime/gc.zig`; [garbage-collection.md](garbage-collection.md) explains them.

**What a stricter mode could do.** Leave both off the global object, or make `deref` always return the target and never run cleanup callbacks, so a program's behaviour does not depend on the collector.

## `RegExp.prototype.compile`

**What it is.** A legacy method that replaces the pattern and flags of an existing regular expression in place.

**Why it is a risk.** A regular expression that one part of the program built and checked can be changed under it by any code that holds a reference, including to a pattern that takes exponential time to match (a denial of service). It also rebuilds a pattern from a string at run time, which is close to the dynamic code jsn otherwise bans, though it only ever produces a regular expression.

**Where it is.** `src/runtime/builtins/regexp.zig` (`regexp_compile`); [regexp.md](regexp.md) explains the engine.

**What a stricter mode could do.** Leave `compile` off `RegExp.prototype`.

## The `RegExp` legacy static accessors

**What it is.** `RegExp.input` (`$_`), `lastMatch` (`$&`), `lastParen` (`$+`), `leftContext`, `rightContext` and `$1` to `$9`: accessors on the `RegExp` constructor that give the input and the result of the last successful match made anywhere in the program.

**Why it is a risk.** They let any code read the last string matched by any other code, such as a token or a password that was checked with a regular expression, without being handed it. `RegExp.input` can also be set by any code.

**Where it is.** `src/runtime/builtins/regexp-legacy.zig`, which `exec` and `split` in `src/runtime/builtins/regexp.zig` update; [regexp.md](regexp.md) explains them.

**What a stricter mode could do.** Leave the accessors off the `RegExp` constructor and stop recording matches.

## Decorators reach private elements

**What it is.** A decorator on a class element gets a context whose `access.get` and `access.set` read and write that element on any instance, a private one included, and a decorator can replace a method, a getter, a setter or the whole class with a function of its own.

**Why it is a risk.** A decorator imported from another package runs when the class is defined, before any instance exists, and can keep the `access` functions, so it can read and change a private field of every instance later, which `#` otherwise keeps from all code outside the class. A decorator that replaces a method can wrap it to record its arguments, such as a password passed to a `login` method, and the class's source shows only the `@name`.

**Where it is.** `ts-parse-decorators.zig` builds a private element's `access` functions into the class, and `src/runtime/builtins/node-typescript-decorators.zig` hands them to the decorators. The helpers module is internal, and the TypeScript parser refuses a `node:internal/` specifier a program's own code names, in `parse_module_specifier` in `ts-parse-modules.zig`, so a program cannot reach the helpers' state or call them on another class; [typescript-decorators.md](typescript-decorators.md) explains it.

**What a stricter mode could do.** Refuse decorators on private elements, or give their context no `access`, and refuse a decorator that replaces a class.

## ECDH's curve arithmetic is not hardened like OpenSSL's

**What it is.** `node:crypto`'s ECDH multiplies points by secret private keys in jsn's own elliptic curve code, `node-crypto-ec.zig`, where node uses OpenSSL's.

**Why it is a risk.** Code that handles a secret key can leak it through how long it takes or which memory it touches. The ladder does the same steps for every key, pads each key to one length and swaps points with masks rather than branches, and the field arithmetic does not branch on its values, but it has not had OpenSSL's review: the point addition branches on the rare cases of a point at infinity or two equal points, which a key within two of the order reaches, the private key passes through JavaScript Buffers in the handle's record, and nothing blinds the scalar or the coordinates as OpenSSL's code does.

**Where it is.** `prime_ladder`, `binary_ladder`, `jacobian_add` and `multiply_secret` in `src/runtime/builtins/node-crypto-ec.zig`, and the record in `src/runtime/builtins/node-crypto-ecdh.zig`, as [crypto.md](crypto.md#ecdh) explains.

**What a stricter mode could do.** Use complete addition formulas so that no case branches, randomize the projective coordinates of each multiplication, keep private keys in native memory that is cleared when freed rather than in Buffers, and refuse curves whose fields are too small to be secure, such as the 112 to 131-bit ones `getCurves` still lists.

## Private elements are stored as symbol-keyed properties

**What it is.** jsn stores a private field, method or accessor, `#x`, as an entry of the object's property table whose key is a private name: a symbol whose hash word has `symbol.private_bit` set. The language keeps such an element out of reach of all code outside the class that declares it.

**Why it is a risk.** Every list of an object's own keys walks the same property table, so a list that forgot the bit would hand out the private name, and the name could then read and change the element with an ordinary property access, as `object[key]`. Until December 2026 that is what happened: `Reflect.ownKeys`, `Object.getOwnPropertySymbols` and `Object.getOwnPropertyDescriptors` listed the private names of an object's private elements, and of a class's static ones, so any code could read and change `#balance` on any instance. The TypeScript conformance tests found it once they compared each test's top-level values.

**Where it is.** `append_table_keys` in `src/runtime/object.zig` builds every own-keys list from the property table and leaves out a key that `symbol.is_private` marks, which "own_property_keys leaves out the private names of private elements" in `object.test.zig` checks, and `examples/language/classes/private-members-hidden-from-keys.js` compares with node. Any new code that walks a property table must skip private names too.

**What a stricter mode could do.** Keep private elements in storage of their own, apart from the property table, so no walk of the table can reach them.
