# Tree shaking the runtime

This is the plan for leaving unused parts of the runtime out of an executable, and how far it is built. The linker now keeps only the runtime code and data a program reaches through the runtime's own references: hello world went from 14.4 MB to 16.2 MB, depending on the target, to 0.68 MB to 0.93 MB (27 December 2026), as an ES module and as CommonJS. Startup now installs only the built-in areas a program keeps and defines only the methods something names; the [stages](#stages) below say what is still to do. [How it works now](#how-it-works-now) describes what is built.

## How it works now

```mermaid
flowchart LR
    runtime["src/runtime, compiled with each function and piece of data in a section of its own"] --> join["zig ld.lld -r, with compiler-rt and the C libraries"]
    join --> packer["pack-runtime (src/pack-runtime.zig)"]
    packer --> package["runtime package, built into jsn"]
    package --> shake["link_program shakes it (runtime-shake.zig)"]
    shake --> exe["executable: the kept nodes, patched as they are written"]
```

- **The runtime package.** `build.zig` compiles the runtime for each processor into a static library with compiler-rt bundled in (`bundle_compiler_rt`), every function and every piece of data in a section of its own, and the C libraries (zlib, brotli, zstd, HdrHistogram_c) with `-ffunction-sections -fdata-sections`. `zig ld.lld -r` joins them into one relocatable object, taking from each C library only the files the runtime calls into. `src/pack-runtime.zig`, a build tool that never goes into `jsn`, turns that object into the runtime package (`src/lib/runtime-pack.zig` gives the format): each allocated section becomes a node, each string of a section of mergeable strings a node of its own, each relocation a 16-byte record aimed at the node that holds its target, and each node lists the nodes it refers to. A reference through a global offset table gets an 8-byte node that holds the address, so the linker needs no table of its own. The exported symbols are sorted by name for a binary search. `jsn` carries both packages, so it is still one self-contained file.
- **Shaking.** `link_program` in `src/lib/linker.zig` takes the roots: `jsn_runtime_start` and every runtime function the program's code calls, whose code relocations hold the index of the symbol in the package. `shake_runtime` in `src/lib/runtime-shake.zig` follows the nodes' references from them, then lays the kept nodes out in package order, which is read-only data, code, then writable data and bss, each segment on its own page. Nodes that follow each other in the package and are both kept stay as far apart as there, so a run of them is one slice of the package; the packer pads each node's bytes to its alignment so that this holds.
- **Writing.** Each run of kept nodes becomes one part of the executable that borrows the package's bytes and carries its patches (`Patch` in `src/lib/executable.zig`), which `part_bytes` applies as the part is read, so the compile holds no copy of the runtime. The pages it reads are released, as the whole runtime image's were. An absolute address in writable data is also listed for the loader, as before. A call to an undefined weak symbol, which zstd makes only after finding the symbol's address zero, goes to the next instruction, as the ELF ABIs have a linker do.
- **Node.js modules.** Each native built-in module has its own runtime function, `jsn_native_module_evaluate:` and its module path, which `exports.zig` exports for each entry of `native_evaluators` in `node-modules.zig` and which the module's body calls (`NativeModule.entry`). So an executable holds the implementations of the modules its program loads and no others. `jsn_native_module_evaluate`, which finds the implementation by path, is still exported, for nothing in a compiled program to call.
- **Built-in areas.** Startup's `install_builtins` (`src/runtime/builtins/registry.zig`) installs the built-in areas, Map and Set, Intl, Temporal and the rest, from the table `kept_installers`, which sits in a section whose name holds `.jsn_weak.`. The packer marks such a node (`weak_references_bit` in `runtime-pack.zig`) and gives it no links, and the shake writes zero into an entry whose target it left out, so startup installs only the areas something else keeps. Three things keep an area:
  - **An intrinsic.** `runtime_state.intrinsic(rt, .map_prototype)` takes the intrinsic at compile time and calls `keep_area`, which leaves an empty relocation to the area's marker, `jsn_area_` and the area's name, in the calling function, so the area is kept exactly when that function is. `area_of` gives each intrinsic's area. An intrinsic picked at run time goes through `intrinsic_in`, which names the one area it can come from, or `intrinsic_of`, which keeps every area through `jsn_area_all`. A function that takes the default prototype as an argument takes it at compile time, or the area with it (`prototype_from_constructor_in`, `species_constructor_in`).
  - **Another area.** An area that puts properties on an object another area makes, as the String methods do on String.prototype, is in the `requires` of that area's entry in `installers`, and the marker of the area that makes the object keeps it. `fundamental` and `global_object` are kept by `install_builtins` itself.
  - **A global's name.** Each area's `globals` lists the global names whose values it makes, and each is exported as `jsn_global_` and the name, at the area's marker. The compiler records the global names each module's code reads or writes (`note_global` in `lower-context.zig`, `LoweredModule.global_names`), and `shake_for_program` keeps the marker each one names. A name no area makes, such as one the program defines itself, has no symbol. `globalThis`, `global` and the `this` of a non-strict function other than the CommonJS wrapper (`this_can_be_global_object` in `lower-expressions.zig`) reach the global object, through which code can read any global, so they keep every area.

  `registry.test.zig` checks all three lists against what installing the areas does: the area each intrinsic comes from, the global names each area makes, and each area that puts a property on another area's object. Each check prints the lines to fix when it fails.
- **Built-in methods.** `define.method` (`src/runtime/builtins/define.zig`), which the built-ins use for every method named by text, reads the method's code from a slot of its own in a section named `.data.rel.ro.jsn_weak.member.`, the method's name, a colon and a tag, and defines nothing when the slot is zero. Such a slot keeps nothing, so `shake_runtime_with_names` in `runtime-shake.zig` keeps a method's code only when both its slot is kept, because the install function that defines it is, and its name is used: by a string constant of the program's code (`LoweredModule.string_names`), or by a kept node that refers to one of the runtime's strings of that text, which is how runtime code names a property it looks up, as in `key_of(rt, "toJSON")`. The name of a method, and of a value `define.named_value` defines, is kept apart from the runtime's strings, so defining a property does not use its name. Each method's slot has a section of its own, told apart by the place of the `define.method` call (`@src()`), so methods that share a name, such as the many `toString`s, are kept one by one. The listing shows, as the reason for a method's code, the kept part that named it. Accessors named by text work the same way through `define.accessor`, whose slot holds the getter's code and the setter's. The console's methods take their code and name from such slots too (`method_member` in `console.zig`), but a console method left out is still defined, with code that throws, since a console's methods are enumerable and `Object.keys(console)` and printing the console list them; nothing calls such a method, since nothing names it. Methods keyed by a well-known symbol work the same way through `define.symbol_method`, as members named `@@` and the symbol's name, such as `@@iterator`: runtime code that looks a property up by a symbol calls `runtime_state.well_known_symbol` with the symbol known when it is compiled, whose empty relocation names the symbol's marker, `jsn_symbol_` and its name, and reaching that marker uses the name; the program uses it by naming the symbol, as `iterator` in `Symbol.iterator`, since any use of a name also uses the symbol of that name. Code that only defines a property keyed by a symbol, or hands the symbol out, as the `Symbol` constructor's properties do, calls `well_known_symbol_value`, which names nothing. Each marker, and `jsn_members_all`, sits in a section of its own, since constants of the same value can otherwise share a node. `getOwnPropertySymbols` counts as a name that lists keys. Node.js modules define the methods of their classes through `node_shared.define_kept_method`, which takes the code from a slot as `define.member` does but defines the method either way, with code that throws when it was left out, so listing and printing the object are as in node. node's primordials copy every built-in's members under names such as `ArrayPrototypePush`, and node's modules read them by those names, so `make_primordial_live` in `runtime-shake.zig` takes a name that starts with the name of a global a built-in area makes, followed by a capital letter, as naming each part of the rest from a capital letter on with that letter in lower case: `prototypePush` and `push`. Reflect's methods look up and list keys they are given, so a program that names `Reflect`, as a global or a property, keeps every member; runtime code that holds Reflect, as the primordials do, names the keys it looks up itself. `showHidden`, the option with which `util.inspect` and `console.dir` list every own key, counts as a name that lists keys (`wildcard_member_names`).
- **Node.js module functions.** A function a Node.js module must make whether or not anything calls it, such as an export, can take its code from `define.kept_code`, which gives the code of `body` when the linker keeps it, as it keeps a method, and otherwise code that throws, which nothing calls, since nothing names the function. Defining or exporting such a function names nothing, so its name is a label there; an import names the export it imports (`import_bindings` in `shake_for_program`). The functions of `node:path` and the CommonJS loader's `createRequire` work this way so far, each under the name it is exported and looked up by.
- **Globals the runtime reads by name.** Runtime code that reads a global by its name, as `node:path` reads `RegExp`, refers to a string of that name, and `shake_runtime_with_names` keeps the marker of the area that makes it (the package's `jsn_global_` symbols). Text that only labels output or defines a global, such as the class names `inspect` and `Object.prototype.toString` write and the names in `constructor_globals`, is a label (`runtime_state.label`), kept apart from the runtime's strings, so it keeps no area. Every method is kept for a program that names a property by a key worked out as it runs (`note_property_key` in `lower-context.zig`: a computed member, a computed key in a pattern, `in` with a key that is not a literal, and `with`), unless the key is a number or a BigInt as long as the bindings it reads hold one, as in `a[i]` or `a[i + 1]`, which names a property by its digits, `NaN`, `Infinity`, `-Infinity` or `undefined`, never a method's name. Lowering notes each store into a binding: the stores of `++` and `--`, of a compound operator other than `+=`, of a declaration's first value and of an assignment whose value is numeric (`is_numeric_expression`) are numeric, reading the bindings their values read, and every other store may be anything (`note_binding_store`). Once the module is lowered, `resolve_numeric_keys` keeps every method when a key reads a binding that is not a var, let or const binding, or that has a store that may be anything, directly or through the bindings its numeric stores read. Every method is kept too for a program whose string constants name a method that looks up, defines or lists keys it is given (`wildcard_member_names` in `linker.zig`), and through `jsn_members_all`, which the Reflect area names. `Walk.make_live` keeps each name it has taken in `named`, so a name the kept code refers to thousands of times is looked at once, but a name that is no member's, no well-known symbol member's and no primordial's, as most of a program's string constants are, is passed over without being kept there: a program of a million `console.log` lines held a million of them, about 60 MB more at the peak of its compile. Proxies call their handler's traps by names such as `get`, which other built-ins' methods have too, so the object operations reach a proxy's internal methods through `proxy.operations`, a slot that keeps nothing, which `proxy.create` keeps. A Storage, node's web storage object, works the same way: the object operations reach its internal methods through `node_webstorage.operations`, which only `create_storage` keeps, so a program that makes no Storage holds none of them, about 16 KB of hello world. Runtime code that lists and reads every own key of what it is given, as the copying of a worker's error to its parent does through `getOwnPropertyNames`, calls `define.keep_all_members`, which keeps every built-in member wherever that code is kept.
- **The listing.** `jsn --runtime-parts <source.js> <executable>` compiles as usual and prints, on standard output, each part of the runtime the executable holds, the largest first, with its size and the chain of references that reached it, back to the runtime function the program's code calls and the file, line and column of the first call, or to `jsn_runtime_start` (`src/lib/runtime-report.zig`).
- **Segments.** The shake lays the kept runtime out on the target format's page size (`target_page_size` in `linker.zig`): 64 KiB for ELF on aarch64, 16 KiB for Mach-O on aarch64 and 4 KiB elsewhere, not the package's page size, which is the largest of these for the processor. Read-only data shares a segment with the code, since the linker writes both into the executable's text segment, so no page of padding sits between them.
- **Measured.** Hello world, `console.log("Hello, world!")`, on 27 December 2026. Both forms are under 1 MB on every target, which [perf-hello-size](../scripts/perf-hello-size.md) holds:

  | Target | ES module, before | nodes cut | areas cut | methods cut | now | CommonJS, before | nodes cut | areas cut | methods cut | now |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | x86_64-linux | 15,888,624 | 3,387,632 | 2,494,704 | 729,328 | 684,272 | 15,890,192 | 3,548,944 | 2,656,016 | 1,017,616 | 907,024 |
  | aarch64-linux | 14,352,624 | 3,277,040 | 2,490,608 | 852,208 | 786,672 | 14,354,192 | 3,409,680 | 2,623,248 | 1,115,920 | 919,312 |
  | x86_64-macos | 16,232,544 | 3,493,536 | 2,593,632 | 748,416 | 703,008 | 16,236,672 | 3,658,656 | 2,758,752 | 1,041,504 | 930,048 |
  | aarch64-macos | 14,734,080 | 3,439,872 | 2,647,296 | 930,048 | 682,368 | 14,734,080 | 3,571,968 | 2,779,392 | 1,194,240 | 864,000 |
  | x86_64-windows | 15,898,112 | 3,397,120 | 2,504,192 | 738,816 | 693,760 | 15,899,648 | 3,558,400 | 2,665,472 | 1,027,072 | 916,480 |

  The sizes are in bytes. "Nodes cut" is the linker leaving out what nothing reaches, "areas cut" is startup installing only the built-in areas that are kept, "methods cut" is defining only the built-in methods that are used, and "now" adds `node:path`'s own calls kept only when used, the target's page size, one segment for the runtime's code and read-only data, and accessors, symbol-keyed methods and the console's methods kept only when named. `jsn` grew from 39.5 MB to 54.0 MB, because a package holds the relocations and the links an image did not need.

What stage 1 found, which differs from the plan as first written:

- The runtime's code reaches itself only through relocations, so the links between functions, data and strings come from the object file itself, and the graph file is needed only for what relocations cannot show: the built-ins and names runtime code finds by number or text, which stage 5 on needs.
- An unoptimized build of the runtime failed to compile then, because of the collector's register spill in `gc.zig`. The runtime is now built debug for every test (CLAUDE.md, "Debug builds for every test"), and each function in its own section gives the links.
- Zig leaves the helper's empty relocation, `R_X86_64_NONE` or `R_AARCH64_NONE`, in the calling function on both processors, as clang did.

## Where it stands, 28 December 2026

Built and on main:

- The linker keeps only the runtime nodes the program reaches, and startup installs only the built-in areas a program keeps.
- Built-in methods, accessors named by text, methods keyed by a well-known symbol and the console's methods are kept only when the program or kept runtime code names them.
- The methods Node.js modules define on their classes (`node_shared.define_kept_method`) and the members node's primordials copy are kept only when named, Reflect keeps every member only when the program names it, and each Node.js module links only the global modules whose globals its own files read.
- A computed key that the compiler can show is a number, as in `a[i]`, keeps no method.
- Hello world is under 1 MB on every target, which `scripts/perf-hello-size.sh` holds.

- A program that makes no async function, generator or async generator holds none of their built-ins: each kind of closure is made by a runtime function of its own (`jsn_async_function_create` and the others). The names of the typed array constructors that the printer of uncaught errors writes are labels, which keep nothing, and the check of `JSN_WORKER_ENTRY` comes in only with `node:worker_threads`.
- A computed key that holds one of the program's own string constants, as in `const k = "log"; console[k]()`, keeps only the members of that name (`resolve_numeric_keys` in `lower-context.zig`).
- The listing's chain from a runtime function the program's code calls ends at the file, line and column of the first call, as in `jsn_console_log, which main.js:3:1 calls`: the linker takes the offset of the first relocation to that function in the module's code and looks it up in the code's source positions (`position_at` in `linker.zig`).
- A test version of jsn stops a program that uses a member the linker left out, and `scripts/check-left-out.sh` runs every smoke test with it, as [Testing](#testing) says. Its first run, on 29 December 2026, found one miss, a worker's error reading Object.prototype's `__defineGetter__` as it was copied to the parent, and every smoke test passes with it now.
- `require(name)` and `getBuiltinModule(name)` with a name worked out as the program runs bring in every built-in module that is not internal, as node can load any of them (`__is_computed_module_call` in `commonjs.zig`). Before, such a call failed for a module the program did not also name with a literal.

Left after it:

- **Values.** Constants and objects defined on built-ins are kept with their area. Each costs a few bytes, and a value on the global object must stay defined whatever names the program uses.
- **Node.js module functions.** Most of the 706 functions the modules make with `make_plain_function` are built by hand in each module, held in the module's state and exported or stored under names that differ from their own, so keeping one only when named needs each module's own care, module by module: a function stored under two names would be left out by a lookup of the one it was not kept by.
- **Other computed keys,** by fixed lists, fixed starts and objects, as [Wildcard references](#wildcard-references) plans.
- **The other startup links:** the event loop's array use, every primitive's methods from a property lookup and the environment table. The index keys of an object's own keys, which every CommonJS program sorts as its start truncates an array, are sorted with a heap sort rather than std.mem.sort's 14 KB block sort (`append_index_keys` in `object.zig`), whose result is the same since no two index keys of one object are equal: hello world went from 792,368 to 775,984 bytes as CommonJS and from 581,904 to 565,520 bytes as an ES module, on x86_64-linux with ReleaseSafe, 29 December 2026. The sort of modules waiting on top-level await, which every program held as an 18 KB block sort since evaluating modules is part of starting any program, is now a heap sort (`module-records.zig`), whose result is the same because no two modules share an [[AsyncEvaluationOrder]]: hello world went from 602,384 to 581,904 bytes on x86_64-linux with ReleaseSafe, 29 December 2026.
- The chains in the listing back to the line of a global's name or of a reach of the global object, which the lowered module does not record with a position.

## The rule

By default nothing is included just in case. Nothing.

A part of the runtime goes into an executable only when the program references it, directly or indirectly. That covers every built-in and each of its members. Startup brings in only what every program needs to run. The program still does exactly what node does.

The target is a hello world under 1 MB (1,000,000 bytes) on every target, as an ES module and as CommonJS.

## What counts as a reference

- **Names in the code.** `Map` references `Map`. `.map` references the `map` of the built-in it is called on, or of each built-in the value could be.
- **Syntax.** `[]` references arrays, and `for...of` references what it calls.
- **What the runtime code it reaches uses:** the names that code reads, such as `toJSON`, and the types it creates, such as the `Map` that `structuredClone` returns.
- **Node.js modules** that an `import`, `require`, `import()` or `getBuiltinModule` names.

### Wildcard references

A name worked out while the program runs, as in `console[level]`, is a wildcard reference: it references all members of that object. The compiler narrows it where the code shows more:

- **The name.** A constant, a fixed list of strings or a fixed start, as in `"get" + part`, leaves only the names that fit. A number leaves none.
- **The object.** The program's own array or object has only what its prototype chain gives it. An unknown value, as in `value[name]`, could be any built-in the program lets out of its hands: the prototypes of the kinds of value it makes, and built-ins it stores, passes or returns. `console` is not one of them when the program only ever writes `console.log(...)`.

These are wildcard references too: writing, deleting and `in` with such a name, listing or copying members, as in `Object.getOwnPropertyNames(value)` and `{ ...value }`, printing a value, and runtime functions that do any of this with what they are given, such as `Reflect.get`. What a reached member leads to counts as well, such as `constructor`. Members are created in node's order, so a listing matches.

Two wildcards reach a lot:

- **The global object.** `globalThis[name]` references every global. So does `value[name]` in a program that passes on `globalThis`, `global` or the `this` of a non-strict function called without an object.
- **Node.js modules.** `require(name)` references every Node.js module that fits. Today it brings in every built-in module that is not internal, whatever the name holds.

A program with wildcards is bigger. Estimates from the source, to be measured in stage 1: about 2 MB for a small program with `value[name]` on an unknown value, and most of the runtime for `globalThis[name]` or `require(name)`. Hello world has none. The runtime code it reaches has them only in printing values, which gets nothing from hello world but text and errors.

## The graph

What each part of the runtime needs is written in one YAML file in the repository, `src/runtime/graph.yaml`. It is generated once, when the plan is built. After that a person edits it, and nothing rewrites it.

```yaml
Date.prototype.toJSON:
  reads:
    - toISOString

JSON.stringify:
  needs:
    - array
    - number-format
  reads:
    - rawJSON
    - toJSON
```

- **A part** is a built-in, a member of one, a Node.js module, or an area of the runtime named after its source file, such as `number-format`. Functions are not listed. One that serves a single built-in or member belongs to it, and any other belongs to its file's area.
- **`needs`** lists other parts. **`reads`** lists names it looks up, which bring in that member of each built-in the value could be. `wildcard: true` marks a part that makes wildcard references to what it is given, such as `Reflect.get`.
- Entries and lists are sorted, one item to a line, so a diff shows exactly what changed. What startup brings into every program is written once, under `startup`, and other parts do not repeat it. A part with nothing to add has no entry.

The linker takes in only parts the graph links to the program or to startup, and within them writes only the functions that are reached.

**The check.** `zig build` compares the graph with the real references in the runtime and changes nothing. It fails, naming both ends, when a reference is missing from the graph, and when a link in the graph has no reference behind it. So cutting a link takes both edits: the line in the graph and the code that made the reference.

**Commits.** A `commit-msg` hook, added to `scripts/install-hooks.sh`, refuses a commit that changes the graph unless its description has a `Graph: <part>: <what changed and why>` line for each part changed. A merge that adds no change of its own passes.

**In `jsn`.** `zig build` reads the YAML with libyaml, an unmodified published release used only by the build, and builds the graph into `jsn` as numbered parts, their links and one table of names. The runtime's relocations are built in beside it, because the linker moves code. A program gets neither.

One command in the compiler shows the runtime parts included in a program, each with its size and why it is there: the chain of references back to the file and line in the program's own code that pulled it in, with a wildcard reference marked as one. The README documents the command when it ships.

## How references are seen

Today runtime code finds built-ins by number (`intrinsic(rt, .map_prototype)`) and names by text (`key_of(rt, "toJSON")`), in over 1,800 places, and neither the linker nor the check can see them.

- One helper takes each fixed name or built-in at compile time and leaves an empty relocation (`R_X86_64_NONE`, `R_AARCH64_NONE`) in the function that calls it, so it counts exactly when that function is kept.
- Making a key from fixed text any other way fails the build. About 270 places pick from a table at run time, which the build cannot see: they change to the helper, and a test build stops on any that is left.
- Making a key from text known only at run time goes through a second helper, which records a wildcard reference.
- The check reads an unoptimized build of the runtime, because optimizing folds functions into their callers and hides links.

## Stages

Each stage ships on its own with every test passing.

- [x] **1. Measure, then decide.** Done: 1 MB is reachable, at about 0.5 MB of runtime once startup creates only the built-ins a program uses, by the relocations of an optimized build with startup's built-ins cut. Build the runtime with its relocations kept. List what hello world reaches, by size and by chain, and what programs with `value[name]`, `globalThis[name]` and `require(name)` reach. Measure what the graph and the relocations add to `jsn`. Prove the helper's relocation and the unoptimized check build in Zig on both processors. End with a yes or no on 1 MB. On a no, stop and report the numbers.
- [ ] **2. Record the references.** Move every fixed lookup to the helper.
- [ ] **3. Make the graph.** Generate the file once, with a throwaway script that is not committed. Add the check, the commit hook and a user guide, linked from the README, on reading the graph, changing it and what each error means.
- [ ] **4. Shake in the linker.** Built: the package, the shake, writing the kept nodes, an entry per Node.js module and `--runtime-parts`. Still to do: one platform layer and its imports per target, and the chain back to the line of a global's name. The chain from a runtime call ends at its file and line. `require(name)` with a computed name brings in every built-in module. `src/lib/linker.zig` follows the graph and writes only what is reached, one platform layer and its system imports included. Add the compiler command that lists the included runtime parts with their sizes and why each is there, document it in the README, and add a test that every part in an executable has a chain. Each Node.js module gets its own entry in place of `evaluate_native_module`, which refers to all of them, and `require(name)` works as in node. The compile time and memory targets do not change.
- [ ] **5. Drop unused built-ins.** Built: an area per built-in area, kept by intrinsics, by the areas that put properties on its objects and by global names, as [How it works now](#how-it-works-now) describes. Still to do: syntax as a reference by itself, which today reaches its built-ins through the runtime functions it calls. The compiler records each module's names, syntax and wildcards, and the linker joins them. Replace `install_builtins`, which creates every built-in at startup, with an entry per built-in.
- [ ] **6. Cut links.** Printing, the garbage collector and the event loop name built-ins directly, and `console.log` reads `process`. Each kept built-in registers its own part instead. Promises, the event loop and the printing of every other kind of value leave startup.
- [ ] **7. Drop unused members,** one by one, by name. Built for methods named by text, as [How it works now](#how-it-works-now) describes. Built too for a key worked out as the program runs that the compiler can show is a number, such as an array index. Built too for accessors named by text and methods keyed by a well-known symbol. Still to do: values, and accessors and symbol-keyed methods defined from a key known only at run time. `node:internal/primordials`, which copies every built-in for `node:buffer`, is shaken through the primordial names its users read (`make_primordial_live`).
- [x] **8. Hold the target.** Done: [perf-hello-size](../scripts/perf-hello-size.md) fails when either hello world reaches 1 MB on any target.

## Testing

node stays the reference, and the examples, the compatibility checklists and JavaScript conformance all run on shaken programs, unchanged. The smoke tests run again with a test build of `jsn` that marks every member it leaves out and stops a program that uses one, so a missed reference shows even where no output changes.

- **The test build.** `zig build -Dcheck-left-out` builds the runtime with `check_left_out` set, a build option that `src/runtime/runtime.zig` exposes and `src/runtime/builtins/define.zig` reads. Where the linker left a method, an accessor or a method keyed by a well-known symbol out, `define.method`, `define.accessor` and `define.symbol_method` then define in its place an accessor whose getter and setter (`left_out_member_body`) write `jsn left out the member <name>, which the program used: tree shaking missed a reference to it.` and stop the program with exit code 70. A call of a function whose body was left out (`left_out_body`) stops it the same way, where the normal build throws a TypeError. Every other build defines nothing in a left-out member's place, so only a lookup by its name can see that it is missing.
- **The check.** `scripts/check-left-out.sh <result-directory>` builds the test version into `<result-directory>/build`, with its own runtime packages, never those `JSN_RUNTIME_PACKAGES` names, and runs every smoke test with it. A smoke test compares each example's output and exit code with node's, so an example that reaches a left-out member fails with exit code 70 and the message naming the member. A program that lists keys keeps every member, so listing keys never meets one of these stand-ins.
- **What a failure means.** The program reached a member that nothing the linker follows named: a lookup through a computed key that the runtime shake did not count, or a runtime function that reads a member by a name it builds. Give the member a reference that the linker sees, such as a `key_of` with its fixed text in the function that looks it up, rather than keeping it whole.

## Not known yet

- **How big real programs are.** Many have wildcards on unknown values.
- **How long the graph is.** Today's source files have about 1,000 links between them besides those to the 14 files nearly everything uses. Links from single members add to that.
- **What `jsn` grows by.** The graph should take well under 0.5 MB. The relocations for both processors could take 5 to 8 MB.
- **CI.** Running the commit check there, for commits made without the hook, needs a change to the workflow, which waits for approval.
