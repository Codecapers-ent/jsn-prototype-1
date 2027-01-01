# Garbage collection

The jsn runtime frees the memory of JavaScript values with a garbage collector: a non-moving, stop-the-world mark-sweep collector that scans the native stacks conservatively and traces heap cells by their kind. This doc explains how the heap hands out memory, when a collection runs, what it marks, how weak references and finalization work and what the rest of the runtime and the compiled code may assume. It is for someone about to change `src/runtime/heap.zig` or `src/runtime/gc.zig`, or to add a kind of cell or an object class. [runtime.md](runtime.md) explains the rest of the runtime.

## In short

- Every JavaScript value that needs memory lives in a **cell** of the heap. A cell never moves once it is allocated, so compiled code and Zig code hold raw pointers to cells in registers, on the stack and in other cells.
- Small cells, up to 16 KiB, come from 64 KiB **blocks** that each hold cells of one size. Larger cells are mapped from the operating system one at a time.
- Allocation counts the bytes it hands out. Once more than the **threshold** has been allocated since the last collection, the next allocation collects first. The threshold is the bytes that were live after the last collection, and never less than 8 MiB.
- A collection **marks** every cell it can reach from the roots: the runtime state, the program's global cells, the module records, the queues of jobs and timers, and the native stacks. Stacks and registers are scanned **conservatively**: any word that looks like a pointer into a cell keeps that cell. Inside a cell, the collector knows where the pointers are.
- Then it **sweeps**: every cell left unmarked goes back on its size's free list, an empty block goes back to a pool any size can use, and an unmarked large cell is unmapped.
- `WeakMap`, `WeakSet`, `WeakRef` and `FinalizationRegistry` hold what they point at weakly. After marking, the collector clears what died from them and queues `FinalizationRegistry` callbacks as jobs. The intern table holds its strings weakly too.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/runtime/heap.zig` | Cell kinds and the cell header, size classes, blocks and chunks, large cells, `allocate_cell`, `cell_containing` and the sweep. |
| `src/runtime/gc.zig` | `collect_garbage`, the roots, the native stack scan, marking and tracing by cell kind, ephemerons, weak containers and finalization. |
| `src/runtime/object-layout.zig` | `trace_object` and `finalize_object`, the tracing and clean-up of each object class, and the layouts of property tables and value arrays. |
| `src/runtime/coroutine.zig` | `scan_resumer_stacks` and `scan_suspended_stack`, the scans of coroutine stacks, and `release_coroutine`. |
| `src/runtime/intern.zig` | `remove_unmarked_strings`, which makes the intern table weak. |
| `src/runtime/module-records.zig` | `mark_module_records`, the roots each module record holds. |
| `src/runtime/system-memory.zig` | The allocator of the runtime's own tables, which the collector does not manage. In the unit tests it hands every block to the debug allocator. |
| `src/runtime/native-resource.zig` | Native resources: memory a built-in keeps outside the heap for an object, freed with the object. |

The unit tests are in `heap.test.zig` and `gc.test.zig`, and `examples/builtins/collections/weak-collections.js` is the smoke test of the weak built-ins. It prints only what does not depend on when a collection runs, because node collects at other times than jsn.

## Two kinds of memory

The runtime takes all its memory from the platform layer's `map_pages`, in multiples of 64 KiB, the mapping granularity of every platform jsn runs on. It splits that memory two ways:

- **The heap** holds every JavaScript value that needs memory: strings, symbols, BigInts, objects and the tables, arrays and environments that objects and functions point to. The collector frees it.
- **System memory**, in `system-memory.zig`, holds the runtime's own tables and queues: the intern table, the job queue, the timers, the module records, the symbol registry's list and the collector's own mark stack. It is a size-class allocator of its own, and the runtime frees each block itself.

The collector does not look inside system memory, except at the lists that [the roots](#roots) name. So a value that the runtime keeps only in a system memory list is invisible to it, and the next collection can free the value's cell. A list of values in system memory must either be one of the roots or hold only values that are also on the native stack. `Runtime.join_stack`, the arrays `Array.prototype.join` is joining, is an example of the second: each array is also held by its `join` call's frame.

A native function that keeps values in a list or slice of its own in system memory across anything that may allocate makes it a root for as long as it runs, with `runtime_state.root_values`, and stops with `unroot_values` in a `defer`:

```zig
var results: std.ArrayList(Value) = .empty;
defer results.deinit(gpa);
runtime_state.root_values(rt, &results.items);
defer runtime_state.unroot_values(rt, &results.items);
```

`root_values` takes the address of the variable or field holding the slice, not the slice, so a list that grows or shrinks after it is rooted stays covered: each collection reads the slice through that address. A slice from `alloc` is filled with `undefined` before it is rooted, so no word of it is left unwritten. A function that returns such a slice roots it while it fills it, and its caller roots it again while it uses it; the function's comment says so. A value in such a list that is copied there from a reachable object is not safe either, since a getter, a proxy or other code the program runs can drop the object's own hold on it. Without a root, the bug shows only when a collection happens to fall between the append and the read, and when no stale copy of the value is left on the native stack, so it can depend on the stack's layout: `RegExp.prototype[Symbol.replace]` once crashed Test262's `character-class-escape-non-whitespace.js` only when the path of the program was 97 to 104 characters long, the lengths that moved its stack so no copy of a collected match was left there.

## Cells

A cell is at least 16 bytes and starts with an 8-byte header, `CellHeader`:

| Bits | Field | What it holds |
| --- | --- | --- |
| 0 to 7 | `kind` | The kind of cell, from the table below. 0 is a free cell. |
| 8 | `marked` | Set by the collector on a cell it reached, cleared by the sweep. |
| 9 | `large` | Set on a cell mapped by itself. |
| 10 to 15 | `kind_bits` | Bits the kind uses, such as a string's storage and whether it is interned. |
| 16 to 23 | `class` | The object class of an object cell. |
| 24 to 31 | `reserved` | Bits the object class uses. |
| 32 to 63 | `flags` | The object flags of an object cell, or a count for other kinds. |

Each kind of cell has a fixed layout, which tracing relies on:

| Kind | Layout | What tracing marks |
| --- | --- | --- |
| `string` | Header, a word holding the length and the hash, then the code units, one or two bytes each. | Nothing. |
| `rope` | Header, length, the left half, the right half. | The two halves. Flattening a rope stores the flat string as its left half and the empty value as its right half, so the rope keeps the flat string alive. |
| `symbol` | Header, the description, the hash. | The description. |
| `bigint` | Header, the limb count, the sign, then the limbs. | Nothing. |
| `object` | The four words every object has (header, prototype, property table, elements), then the words of its class. | See [objects](#objects). |
| `property_table` | Header, two words of counts and capacities, one entry of four words per property (key, value or getter, setter, attributes), then the hash index. | The words of every entry. |
| `value_array` | Header, capacity, then the values. | Every value up to the capacity. |
| `environment` | Header, whose `flags` is the slot count, the parent environment, then the slots. | The parent and every slot. |
| `byte_array` | Header, then raw bytes: an `ArrayBuffer`'s data or a `Map`'s hash index. | Nothing. |

Tracing a word goes through `mark_word`, which accepts both a NaN-boxed value and a raw pointer (see [scanning a word](#scanning-a-word)). So a slot may hold either, and unused words are 0, which marks nothing. Allocation zeroes every cell, so a cell's words are 0 until its owner fills them.

### Objects

`object_layout.trace_object` traces an object cell:

1. It marks the prototype, the property table and the elements, the four words every object has.
2. For a `WeakMap`, `WeakSet`, `WeakRef` or `FinalizationRegistry`, it hands the cell to `gc.trace_weak_object` and stops (see [weak references](#weak-references-and-finalization)).
3. Otherwise it scans every word after the first four up to the end of the cell, as `mark_word` does. So the words a class adds are traced conservatively: a class needs no tracing code of its own as long as each of its words is a value, a raw pointer to a cell or an integer. An integer that happens to look like a pointer into a cell keeps that cell alive, which costs memory but is never wrong.
4. For a generator, an async generator or an async function, it also scans the stack of the object's coroutine while the coroutine is suspended (see [coroutine stacks](#coroutine-stacks)).

A new object class that holds anything else outside the heap, as a coroutine object holds its stack, adds its tracing to `trace_object` and its clean-up to `finalize_object`.

## The heap

```mermaid
flowchart TB
    subgraph chunk["Chunk: 1 MiB, aligned to 64 KiB"]
        direction LR
        b0["Block<br>16-byte cells"]
        b1["Block<br>48-byte cells"]
        b2["Block<br>16-byte cells"]
        b3["Unused block"]
        bn["... 16 blocks"]
    end
    subgraph block["Block: 64 KiB"]
        direction LR
        header["Header, 64 bytes<br>cell size, cell count,<br>size class, next block"]
        c0["Cell 0"]
        c1["Cell 1"]
        cn["... cell count cells"]
    end
    b1 --> block
    large["Large cell<br>mapped by itself,<br>a multiple of 64 KiB"]
```

### Size classes

A request for a cell rounds up to one of 36 size classes:

| Classes | Cell sizes |
| --- | --- |
| 0 to 7 | 16 to 128 bytes, in steps of 16. |
| 8 to 35 | Four steps between each power of two from 128 to 16 KiB: 160, 192, 224 and 256, then 320, 384, 448 and 512, and so on up to 10240, 12288, 14336 and 16384. |

`size_class_of` gives the class of a size, or null for a size over 16 KiB, and `cell_size_of` gives the cell size of a class. The steps keep the space a cell wastes to at most a quarter of its size above 128 bytes.

### Blocks and chunks

Small cells come from blocks of 64 KiB, each aligned to 64 KiB, so clearing the low 16 bits of any address inside a block gives the block. The first 64 bytes of a block hold its `BlockHeader`: the cell size, the cell count, the size class and the next block in a list. The cells follow, as many as fit: `(65536 - 64) / cell size`, so 4092 cells of 16 bytes or 3 cells of 16 KiB.

The heap maps memory for blocks one chunk at a time. `__allocate_cell_map_chunk` maps 1 MiB plus one block, so that the 1 MiB starting at the first 64 KiB boundary fits inside, and cuts those 16 blocks into the list of unused blocks. The heap keeps the start of each chunk's blocks in `chunk_starts`, sorted, and the address of each mapping in `chunk_mappings`. Chunks are never unmapped while the program runs: an empty block goes back to the unused blocks for any size class to take.

Each size class has a list of its blocks, `class_blocks`, linked through the headers, and a free list, `free_lists`. A free cell's first word is 0, the free kind, and its second word is the next free cell of its class.

### Large cells

A cell over 16 KiB is mapped by itself, rounded up to a multiple of 64 KiB, with `large` set in its header. The heap keeps every large cell's address and length in `large_cells`, sorted by address. The sweep unmaps a large cell that died. The platform's fresh mappings are zeroed, so a large cell needs no clearing.

### Allocating

`allocate_cell(rt, size, kind)` is the only way to get heap memory. Every allocation in the runtime goes through it: `object.allocate_object`, `string.zig`, `symbol.zig`, `bigint.zig`, `property-table.zig`, `value-array.zig`, `collection-table.zig`, `typed-array-buffer.zig` and the environment allocation in `exports.zig`, which compiled code calls.

1. It adds `size` to `bytes_since_collection`. If that is now over `collection_threshold`, it runs a whole collection first.
2. For a size over 16 KiB, it maps a large cell.
3. Otherwise it takes the first cell of the size class's free list. When the list is empty, `__allocate_cell_refill` takes an unused block, mapping a new chunk if none is left, gives it the class's cell size and threads all its cells onto the free list.
4. It zeroes the whole cell, sets the header's kind and returns the cell's address.

A collection runs only inside `allocate_cell`, before the new cell is taken, and only on the thread that runs the program. So code between two allocations never sees a collection, and the cell a caller has just allocated is never collected before the caller stores it somewhere. Running out of memory, for a chunk, a large cell or one of the heap's own lists, ends the process with `Fatal: the runtime ran out of memory.`

### Finding the cell of an address

`cell_containing(heap, address)` returns the start of the live cell that contains an address, or null. The collector calls it for every word it scans, so it is cheap:

1. A binary search in `chunk_starts` finds the chunk the address could be in.
2. Inside a chunk, clearing the low 16 bits gives the block. The address is in no cell if the block is unused (its cell size is 0), if it falls in the block's header or past its last cell, or if the cell it falls in is free.
3. Otherwise the cell is `block + 64 + index × cell size`, where the index is the address's offset past the header divided by the cell size.
4. An address in no chunk is looked up in `large_cells` with a binary search.

Any address inside a cell finds the cell, so a pointer to the middle of a cell, such as a pointer to a string's code units or to a slot of an environment, keeps the whole cell alive. `size_of_cell` gives a cell's size the same way: its block's cell size, or its large mapping's length.

## When a collection runs

The heap counts the bytes requested since the last collection in `bytes_since_collection`. An allocation that takes the count over `collection_threshold` collects first. At the end of each sweep:

- `live_bytes` is set to the bytes of the cells that survived, each counted at its full cell size or large mapping.
- `bytes_since_collection` goes back to 0.
- `collection_threshold` becomes `live_bytes`, but never less than `minimum_collection_threshold`, 8 MiB.

So a program whose live data stays under 8 MiB collects once every 8 MiB of allocation, and a short program never collects at all. A program with more live data lets the heap grow to about twice its live data before it collects again, so the time spent collecting stays in proportion to the time spent allocating.

No JavaScript API starts a collection, and the runtime has no other trigger. `collection_count` counts collections for the tests.

The heap also counts what `node:v8`'s statistics report, as [v8.md](v8.md) explains: `total_allocated_bytes` adds up the size every `allocate_cell` call asks for, and `heap_figures` walks every block given to a size class to add up the cells that are not free, with the chunks and large cells. System memory keeps `live_bytes` and `peak_bytes`, the bytes of its live blocks, each counted at its block size or mapping length, which a resize never changes, since a block is resized only within its size.

## A collection

`gc.collect_garbage` runs a whole collection while the program waits:

```mermaid
flowchart TD
    start(["allocate_cell finds the threshold passed"]) --> roots["Mark the roots:<br>the Runtime, its queues and lists,<br>the program's global cells, the module records"]
    roots --> stacks["Scan the native stacks:<br>the registers, the running stack,<br>the stacks of the coroutines that resumed it"]
    stacks --> drain["Drain the mark stack:<br>trace each marked cell by its kind"]
    drain --> ephemerons["Mark WeakMap values whose keys are marked,<br>until nothing new is marked"]
    ephemerons --> clear["Clear the weak containers:<br>dead WeakMap and WeakSet entries, WeakRef targets,<br>FinalizationRegistry cells, which queue cleanup jobs"]
    clear --> intern["Remove unmarked strings<br>from the intern table"]
    intern --> sweep["Sweep: free unmarked cells,<br>finalize coroutine objects,<br>release empty blocks, unmap dead large cells"]
    sweep --> bind["Turn the queued cleanup jobs<br>into calls of cleanup(heldValue)"]
    bind --> done(["allocate_cell takes its cell"])
```

When `Runtime.gc_hook` is set, `collect_garbage` calls it with `true` before marking starts and with `false` after the cleanup jobs are bound, as V8 calls its GC prologue and epilogue callbacks. `node:v8` sets it once a `GCProfiler` starts, and it records the heap's figures without allocating heap memory, as [v8.md](v8.md#gcprofiler) explains.

While it runs, `heap.collecting` is set, and `allocate_cell` asserts that it is not, because nothing may allocate heap memory during a collection. The collector itself allocates only from system memory: the mark stack and the list of weak containers. That is why the bound functions for `FinalizationRegistry` callbacks are made after the sweep.

### Marking

The collector marks with a work list, the mark stack: a list of cell addresses in system memory.

- `mark_cell` sets a cell's mark and pushes the cell, unless it is marked already. So each cell is pushed and traced at most once, and cycles end.
- `drain_mark_stack` pops cells and traces each with `trace_cell`, which marks the cells its words point to by its kind, until the stack is empty.

Marking is depth-first and never recurses on the native stack, so a long linked list or a deep tree marks in constant native stack space. The mark stack itself grows as far as the heap's shape needs.

### Scanning a word

`mark_word` decides whether a word points to a cell:

1. A word whose top 16 bits are the tag of a string, a symbol, a BigInt or an object (`0xFFFB` to `0xFFFE`) is a NaN-boxed value, and its low 48 bits are the address.
2. Any other word is taken as a raw address if it is at least 4096 and fits in 48 bits. A number is never in that range unless it is a tiny subnormal, and the special values have the tag `0xFFFA`, so neither looks like a pointer.
3. `cell_containing` turns the address into the cell that holds it, if any, and `mark_cell` marks that cell.

Every root, stack word and traced word goes through `mark_word`. The only precise steps are the ones that already know a word is a cell pointer: an object's property table and elements, and the internal words of the weak containers.

### Roots

`mark_roots` marks from everything the runtime holds outside the heap:

| Root | What it holds |
| --- | --- |
| Every word of the `Runtime` | The pending exception, the intrinsic objects, the well-known symbols, the interned common names, `console.count`'s counters and every other value field. The whole struct is scanned word by word, so a new value field of the `Runtime` is a root without any change to the collector. |
| `symbol_registry` | The symbols of `Symbol.for`, which never die. |
| `jobs` | Every queued job's operands: promise reactions, thenable jobs, `queueMicrotask` callbacks and `FinalizationRegistry` cleanups. The jobs already run are scanned too until they are taken off the list, at the latest when they are half of it ([async.md](async.md)). |
| `timer_slots` | Every timer's callback, arguments and `Timeout` object. |
| `descriptor_reads` | What each read of a descriptor gives its callback, and its async context. |
| `immediates` | Every `setImmediate` callback, its arguments and its `Immediate` object. |
| `unhandled_rejections` | Promises rejected with no handler, waiting to be reported. |
| `rooted_values` | The slices of values in system memory that native functions running now have registered with `runtime_state.root_values`, such as the matches of `RegExp.prototype[Symbol.replace]`, the objects `inspect` is formatting and the entries of a zip archive being read. |
| The program's global cells | Every top-level binding of every module, the namespace cells, and the cached string constants, BigInt literals and template objects of the compiled code. |
| The module records | Each module's top-level promise, evaluation error, namespace, `import.meta` object and the text of its pending top-level `await`. |

The intern table is not a root. It holds every interned string weakly (see [the intern table](#the-intern-table)).

### Native stacks

`scan_native_stacks` finds the pointers that compiled code and runtime functions hold in their frames and registers:

1. `spill_registers` stores the general-purpose registers into a 32-word buffer in the collector's own frame: `rax` to `r15` on x86-64, and `x0` to `x17` and `x19` to `x30` on aarch64. A pointer held only in a register, in any frame between the program and the collector, is then on the stack.
2. It scans every word from that buffer up to the top of the stack the program is running on: `rt.stack_base` on the native stack, or the top of the running coroutine's stack.
3. `coroutine.scan_resumer_stacks` scans the stacks of the code that resumed the running coroutine, and of the code that resumed that one, down to the native stack. Each resumer's stack is scanned from the stack pointer it saved when it switched away, which is below the callee-saved registers `switch_stack` pushed, up to its top.

`rt.stack_base` is the frame address of `jsn_runtime_start`, which records it when it creates the runtime, so the scan covers every frame the program runs in. The unit tests record the frame of the test instead, or on Windows the top of the thread's stack, because there the frame pointer can point below some of the frame's locals.

The scan is conservative: it cannot tell a pointer from an integer that looks like one, so it keeps every cell any word points into. Such a false pointer only keeps a dead cell until the word changes, and because cells never move, nothing on the stack ever needs to be updated. This is what lets compiled code keep values in its frame slots and registers with no stack maps.

The registers spilled are the general-purpose ones only. Floating-point and SIMD registers are not saved, so a heap value must not live only in one of them across an allocation. The compiled code keeps values in general-purpose registers and frame slots.

### Coroutine stacks

A generator, an async function, an async generator and an async module body each run on a coroutine with a 256 KiB stack of its own ([runtime.md](runtime.md#coroutines-generators-and-async-functions) explains them). The collector scans three kinds of coroutine stack:

| Coroutine | When it is scanned |
| --- | --- |
| The one running now | As the current stack, from the spilled registers to its top. |
| The ones that resumed it, in a chain | By `scan_resumer_stacks`, as above. |
| A suspended one | When its generator or async function object is traced, by `scan_suspended_stack`, from its saved stack pointer to its top. |

So a suspended generator's frames, the locals of the body waiting at a `yield` or an `await`, live exactly as long as the generator or async function object is reachable. A suspended async function is reachable through the reaction registered on the promise it awaits. A coroutine that has not started yet or has finished is not scanned, because its stack holds nothing.

When the sweep frees a generator, async generator or async function object whose coroutine is still allocated, `finalize_object` gives the coroutine's stack back with `coroutine.release_coroutine`. The stack goes to the pool of up to 16 stacks for the next coroutine, or is unmapped when the pool is full. So a generator that is dropped before it finishes costs no stack once it is collected.

### The intern table

The intern table keeps one string cell for each distinct property name ([runtime.md](runtime.md#strings)). It lives in system memory and is not a root. After marking, `intern.remove_unmarked_strings` replaces every unmarked string in the table with the removed marker, so the sweep can free strings that only the table held. A name that the program, a property table or a `Runtime` field still uses is marked and stays interned, so property keys keep comparing by address.

### Sweeping

`heap.sweep_heap` frees every cell left unmarked and clears the marks of the rest, so the next collection starts with every mark clear:

1. It empties every free list, then walks each size class's blocks. In each block it walks the cells from the last to the first. A marked cell has its mark cleared. An unmarked cell that is not already free is finalized with `gc.finalize_cell` and pushed onto the free list, and so is every free cell. So each free list is rebuilt, in address order within each block.
2. A block with no live cell is taken out of its class. Its cells were pushed last, so they are the first ones on the free list, and the sweep pops them off before it puts the block on the unused blocks for any size class to take.
3. It walks the large cells. A marked one has its mark cleared, and an unmarked one is finalized, taken out of `large_cells` and unmapped.
4. It records the live bytes and sets the next threshold (see [when a collection runs](#when-a-collection-runs)).

A free cell's memory is reused as is: allocation zeroes it before handing it out. `gc.finalize_cell` runs only for objects, and only coroutine objects and native resources need it. Finalizing runs no JavaScript and allocates nothing.

## Native resources

A built-in that keeps memory outside the heap for a JavaScript object, such as a hash's state, a cipher, an HTTP parser, an HTTP/2 session or stream, a SQLite database or statement, or a running `GCProfiler`, keeps it in a native resource: an object of class `native_resource` (`NativeResourceObject` in `object-layout.zig`) that holds the memory's address and the function that frees it. `native-resource.zig` makes one with `create(rt, T, value)`, reads it with `get(T, resource)` and frees it early with `release(rt, resource)`, as a hash does when it is digested. The built-in keeps the resource in the hidden record of the object it serves, so the resource lives as long as that object.

`finalize_object` releases a native resource the sweep frees, and `heap.deinit_heap` finalizes every cell still in use before it unmaps the heap, so `realm.destroy_runtime` releases every resource that is still live. Releasing calls the held type's `release_native(*T, *Runtime)`, when it has one, to free what it owns in turn, then frees the `T`. Releasing twice does nothing. So memory a program drops without finishing with it is freed when the collector frees the object, and nothing is left when the runtime ends; the unit tests' leak check, which [testing.md](testing.md#every-test-is-checked-for-leaks) explains, holds every built-in to this.

```mermaid
flowchart LR
    create["native_resource.create"] --> held["record of the JavaScript object<br>keeps the resource"]
    held -->|"operation ends"| release["native_resource.release"]
    held -->|"object collected"| finalize["finalize_object"]
    held -->|"runtime destroyed"| teardown["deinit_heap finalizes<br>every live cell"]
    finalize --> free["release_native, then free"]
    teardown --> free
    release --> free
```

## Weak references and finalization

Four object classes hold some of their references weakly. `trace_object` hands each to `gc.trace_weak_object`, which marks only their strong parts and records the cell in `weak_containers`, the collection's list of weak containers:

| Class | Marked strongly | Held weakly |
| --- | --- | --- |
| `WeakMap` | The entries array and the hash index, but not the keys and values in them. | Each key, and each value until its key is found live. |
| `WeakSet` | The entries array and the hash index. | Each member. |
| `WeakRef` | Nothing past the four common words. | The target. |
| `FinalizationRegistry` | The cleanup callback, the array of registrations and each held value. | Each target and each unregister token. |

The entries array of a `WeakMap` or `WeakSet` is marked with `mark_without_tracing`, which sets its mark without pushing it, so its words are not traced. The array of each weak container also carries a bit in its header, `kind_bit_weak`, so its words are left alone too when a word on the stack points at the array, as it does while the array grows. Without it, one such word kept every key alive until a later collection. A `WeakMap` keys its hash index by the key's word, its address, which is safe because a key never moves and a dead key's entry is cleared in the same collection that frees the key, before its address can be reused.

### Ephemerons

A `WeakMap` value must stay alive while its key does, and must not keep its key alive, even when the value points back to the key. `mark_ephemerons` does this after the first drain:

1. For each recorded `WeakMap` and `WeakSet`, it marks the value word of every entry whose key is marked or is not a heap cell.
2. If that marked anything, it drains the mark stack. Draining can mark more keys, and can record more weak containers, which the loop then visits too.
3. It repeats over all the recorded containers until a whole pass marks nothing new.

`is_live` is the test it uses: a word that is not a heap value, or that points outside the heap, counts as live, and a cell counts as live when it is marked.

### Clearing

Once marking is complete, `clear_weak_containers` removes from each recorded container what is about to be freed:

- **`WeakMap` and `WeakSet`.** An entry whose key died gets the empty value as its key and `undefined` as its value, and the collection's size drops by one. That is the same state a `delete` leaves, so iterating code and the hash index already skip it, and the table drops the entry the next time it compacts.
- **`WeakRef`.** A target that died is replaced with `undefined`, so `deref()` returns `undefined` from then on. A target lives until the job that made the `WeakRef` or read it ends, because both add it to `rt.kept_objects`, the specification's `AddToKeptObjects`, which is a root. `run_jobs` empties that list when the job queue is empty, as V8 does.
- **`FinalizationRegistry`.** `clear_registry` walks the registrations, each three words: the target, the held value and the unregister token. For each target that died it queues a cleanup job on the runtime's job queue with the cleanup callback and the held value, and drops the registration. A live registration whose token died keeps the empty value as its token, so `unregister` can no longer match it. The registrations left are moved together, and the words after them are set to `undefined`.

Then the list of weak containers is freed. `weak_containers` is the one variable of the runtime outside the `Runtime` struct: a `threadlocal` in `gc.zig`. The runtime image is built single-threaded, so in an executable it is one ordinary variable in the image's writable data. The unit tests run on the host, where each test thread gets its own.

### Cleanup jobs

The sweep may not allocate, but a cleanup job must call `cleanup(heldValue)`, and a job holds one function. So after the sweep, `bind_cleanup_jobs` replaces the callback of each job this collection queued with an internal bound function of the callback and the held value, made by `bound_cleanup_call`. That bound function has a `null` prototype and is never seen by the program, so making it cannot run a proxy trap. Until then the job's own words keep the callback and the held value alive, because the job queue is a root. The jobs run with the other microtasks, after the code that allocated finishes its turn, never inside the allocation that collected.

### Differences from the specification

- Collections run only when allocation passes the threshold, so a program cannot predict when a `WeakRef` is cleared or a cleanup callback runs. The specification allows this. The smoke tests print nothing that depends on it.
- A false pointer on a stack can keep a dead object, and with it its `WeakRef` target or registration, alive for one more collection.

## Testing the collector

A collection runs only once 8 MiB or more were allocated since the last one, so most programs, and most tests, never see a collection at the moment a bug would show. Three checks make it show:

- **The stress build.** `zig build -Dgc-stress=<n>` builds the runtime package with `gc_stress_interval` set to `n` (`build.zig`, `runtime.zig`), which `heap.zig` reads as `stress_interval`. `allocate_cell` then runs a whole collection before every `n`-th allocation as well as at the threshold (`__stress_due`), and the sweep overwrites every cell it frees, past the two words of the free list, with `stress_spoil_byte`, 0xA5. A value that only an unscanned place holds is freed at the next allocation and its cell spoiled, so a later read shows a wrong value or crashes, rather than reading what the cell still held. Allocations that `collect_garbage` itself makes after the sweep, binding cleanup jobs and calling the GC hook, are let through without a collection inside the collection (`Heap.stress_paused`). Every other build, the unit tests' and the compiler's included, has `stress_interval` 0, and the check compiles away. [check-gc-stress.sh](../scripts/check-gc-stress.sh) builds `-Dgc-stress=<n>` into its result directory, with `n` from `GC_STRESS_INTERVAL`, and runs every smoke test and a share of JavaScript conformance with it, and the same share with the normal build: a test that passes only with the normal build is a bug. `n` is 97 by default, the fast mode, which CI's stress job runs after every push, and 1 in the full mode, a collection before every allocation, which takes some programs more than an hour; the setting is the only difference between the two. The pre-commit hook leaves the check out, to keep the commit check short; `scripts/test-everything.sh --only gc-stress` runs its smoke tests by hand. Its smoke tests take their time limit from `JSN_SMOKE_TIME_LIMIT`, since collections this often make each run many times slower.
- **What holds values.** `examples/gc/holds-values.js`, which [test-gc.sh](../scripts/test-gc.sh) runs against node, gives every kind of value that holds others, from objects, closures, per-iteration loop bindings, wrapper objects, registered symbols, static blocks and private fields to suspended and delegating generators, async functions, `for await`, promises and their combinators, iterators, timers, `process.nextTick` arguments, buffered stream chunks, message ports, async disposable stacks, typed arrays, node's emitters and a second module's exports, live bindings and namespace (`examples/gc/holder-module.js`), a value nothing else holds, allocates many times the threshold and reads them all back. The unit test "an object of every class keeps the values its own words hold through collections" in `gc.test.zig` holds that `trace_object` scans every word of every class but the weak containers, which have tests of their own.
- **Flat memory.** [perf-gc-flat-heap.sh](../scripts/perf-gc-flat-heap.sh) runs each long program in `scripts/perf-gc-programs` for 20 and for 80 rounds, each round making values nothing keeps once it ends, and fails when the longer run's peak memory is more than 8 MiB above the shorter one's, which a value never freed, or memory outside the heap that never goes with its object, would show.

## What the rest of jsn may assume

Every part of the runtime and the compiled code relies on these properties. A change to the collector must keep them, or change every place that relies on them.

- **Cells never move.** Compiled code holds environments as raw pointers and reads their slots with plain loads. Runtime functions hold `*Object`, string and table pointers in Zig locals across calls that allocate. Hash tables key objects by address.
- **Stores need no barrier.** Every collection marks the whole heap from the roots, with the program stopped, so a store into a cell is a plain store, with no write barrier and no remembered set.
- **Collections happen only in `allocate_cell`.** Code that does not allocate, directly or through anything it calls, cannot see a collection. Code that does allocate must keep every cell it still needs somewhere the collector looks: in a local variable or a register, in a field of a reachable cell, or in a root.
- **Registers and frames are roots.** Compiled code needs no stack maps and no handles: a value in a frame slot or a general-purpose register at the moment of an allocation keeps its cell.
- **Cells start zeroed.** A newly allocated cell is all zeros except its kind, so a word the owner has not written yet marks nothing.
- **System memory is not scanned.** A value kept only in a system memory list, other than the roots listed above and the slices registered with `root_values`, is not seen.

## Adding to the heap

- **A new object class.** Put its words after the four common words of `Object`. If each word is a value, a raw pointer to a cell or an integer, `trace_object` traces it with no change. If it holds memory outside the heap, add the release to `finalize_object`. If it must hold something weakly, handle it in `trace_weak_object`, `mark_ephemerons` if it is an ephemeron, and `clear_weak_containers`, and add a test to `gc.test.zig`.
- **A new kind of cell.** Add it to `CellKind` and give `trace_cell` its layout. Tracing must know the cell's length from the cell itself, as a value array keeps its capacity and an environment keeps its slot count in its header.
- **A new root.** A value field of the `Runtime` is a root already. A new list of values in system memory that lasts beyond one native call needs a scan in `mark_roots`, unless every value in it is always also on the stack. One a native function keeps only while it runs is registered with `runtime_state.root_values` instead.
- **Tests.** `heap.test.zig` tests the size classes, blocks, large cells, `cell_containing` and the sweep. `gc.test.zig` tests marking, stack scanning, tracing by kind, weak containers, ephemerons and finalization, `collect_garbage` on cells only a stack slot holds, and `mark_roots` on a slice registered with `root_values`. Each new path needs a test there, since the runtime's lines are held to full coverage.
