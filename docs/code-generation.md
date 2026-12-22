# Code generation

This doc explains how jsn turns a module's syntax tree into machine code: the IR that lowering produces, how lowering maps JavaScript onto it, and how the x86-64 and aarch64 backends turn each IR instruction into instructions with jsn's own encoders. It is for someone about to change lowering, the IR, a backend or an encoder. [how-it-works.md](how-it-works.md) explains the whole pipeline, and [executables.md](executables.md) explains how the linker places the machine code in an executable for each operating system.

There are two backends, one per processor. The machine code does not depend on the operating system: Linux, macOS and Windows on x86-64 get the same code, and Linux and macOS on aarch64 get the same code. Everything that differs between operating systems is in the executable writers, the startup routine and the runtime's platform layer.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/lib/ir.zig` | The IR: slots, labels, the 14 instructions, functions and data blobs, and `is_valid_function`. |
| `src/lib/lower-builder.zig` | `FunctionBuilder`, which hands out slots and labels and appends instructions. |
| `src/lib/lower-context.zig` | The state lowering shares, bindings and where they live, calls, the exception handler and the stack of control entries. |
| `src/lib/lower-module.zig` | `lower_module`, the entry point: one module's syntax tree to IR functions, data blobs and its module record. |
| `src/lib/lower-functions.zig` | Functions, prologues, closures and `super(...)`. |
| `src/lib/lower-statements.zig` | Scopes, control flow, `try`, `catch` and `finally`, `using` declarations, as [using-declarations.md](using-declarations.md) explains, and `emit_exit`. |
| `src/lib/lower-expressions.zig` | Expressions, calls, literals, templates, `yield` and `await`. |
| `src/lib/lower-references.zig` | Assignment, update and `delete`. |
| `src/lib/lower-patterns.zig` | Destructuring. |
| `src/lib/lower-iteration.zig` | `for-in`, `for-of` and `for await`. |
| `src/lib/lower-classes.zig` | Classes, fields, private names and static blocks. |
| `src/lib/machine-code.zig` | What a backend makes: `MachineFunction`, `Relocation`, `RelocationKind` and `Target`. |
| `src/lib/x86-64-backend.zig` and `src/lib/x86-64-encoder.zig` | The x86-64 backend and its instruction encoder. |
| `src/lib/aarch64-backend.zig` and `src/lib/aarch64-encoder.zig` | The aarch64 backend and its instruction encoder. |
| `src/lib/linker.zig` | Runs the backend on each module's functions, resolves relocations and checks the size limits. |

## The IR

Each compiled JavaScript function becomes one IR function: a list of instructions over 8-byte **frame slots**, with **labels** that jumps go to. The IR has no types, no registers and no operators. Every JavaScript operation, from `+` to a property read, is a call to a runtime function by its symbol name, so the instructions only move 64-bit words, compare them with constants, branch and call.

```mermaid
flowchart LR
    tree[/"Syntax tree of one<br>top-level item"/] --> analysis["Scope analysis<br>where each binding lives"]
    analysis --> lowering["Lowering<br>lower-*.zig"]
    lowering --> ir[/"IR functions<br>and data blobs"/]
    ir --> backend{"Processor"}
    backend -->|x86_64| x86["x86-64 backend<br>and encoder"]
    backend -->|aarch64| arm["aarch64 backend<br>and encoder"]
    x86 --> machine[/"Machine code<br>and relocations"/]
    arm --> machine
    machine --> linker["Linker<br>places code, patches relocations"]
```

### Slots, labels and ids

- **Slots.** A slot is 8 bytes of the function's stack frame, numbered from 0. Slots 0 to 5 are the **parameter slots**: the runtime state, the callee, `this`, the argument count, the pointer to the arguments and `new.target`, which the prologue stores from the argument registers (`ir.parameter_slots`). Consecutive slots have rising addresses, so a run of slots can be passed to the runtime as an array.
- **Labels.** A label is a place in the function's instructions, numbered from 0 within the function.
- **Ids.** `FunctionId`, `DataId` and `GlobalId` name a compiled function, a read-only data blob and an 8-byte writable program cell. Lowering numbers them from 0 within its module, and the linker maps them to program-wide ids (see [module-local ids](#module-local-ids)).

### Instructions

| Instruction | What it does |
| --- | --- |
| `label` | Marks the place of a label. |
| `jump` | Goes to a label. |
| `load_constant` | Puts a 64-bit constant in a slot. |
| `move` | Copies one slot to another. |
| `load_field` | Loads the word at a pointer in a slot plus an offset, a multiple of 8. |
| `store_field` | Stores a slot at a pointer in a slot plus an offset. |
| `address_of_slot` | Puts the address of a slot in a slot. |
| `load_function_address` | Puts a compiled function's code address in a slot. |
| `load_data_address` | Puts a data blob's address in a slot. |
| `load_global_address` | Puts a program cell's address in a slot. |
| `call_runtime` | Calls a runtime function by name with up to six slots as arguments, stores the result in a slot or drops it, and goes to a label when the result is the exception value, if the call names one. |
| `branch_if_equal` | Goes to a label when a slot holds a constant. |
| `branch_if_not_equal` | Goes to a label when a slot does not hold a constant. |
| `return_value` | Returns a slot's value. |

`ir.values` holds the NaN-boxed constants lowering compares with, such as `undefined`, `true`, the empty value and the exception value, so lowering and the runtime agree on them.

A **data blob** is read-only bytes with an alignment and the places in it that hold the address of a compiled function or of another blob, which the linker fills in. String constants, `FunctionInfo` records and template records are blobs.

`ir.is_valid_function` checks that every instruction uses only its function's slots and labels, that offsets are multiples of 8 and that no call has more than six arguments. Both backends assert it before they generate code, so a lowering bug shows up before it becomes wrong machine code.

## Lowering

`lower_module` lowers one module's syntax tree, one top-level item at a time as the parser hands them over. It runs in a load worker, in parallel with the other modules, so everything it makes is module-local. The result, a `LoweredModule`, holds the module's IR functions, data blobs, the number of program cells it needs, its module record and its imports and exports.

### Building a function

`FunctionBuilder` builds one IR function. It hands out slots like a stack: `allocate_slots` takes the next free slots, and `release_slots` gives back every slot from a mark up. Lowering takes a mark before an expression or a scope and releases to it after, so the slots of a finished expression are reused by the next, and the frame is only as large as the deepest nesting needs. The arguments of every runtime call go into one list for the whole function, so a call needs no allocation of its own.

Every function starts the same way (`init_function_lowering`):

- Label 0 is the function's **throw label**. `finish_function` places it at the end, with code that returns the exception value.
- Slot 6, the first after the parameters, is the **return slot**, where a `return` keeps its value while `finally` blocks run.
- The current **handler**, the label an exception goes to, starts as the throw label.

### Where bindings live

Scope analysis decides where each binding lives, and `binding_place` turns that into code for each access:

| Place | Which bindings | How code reaches it |
| --- | --- | --- |
| A frame slot | A binding no closure captures. | The slot itself. |
| A program cell | A binding at the top level of a module, and every import. | `load_global_address`, then `load_field` or `store_field` at offset 0. |
| A heap environment | A binding a closure captures. | The environment pointer, walked up through parent links with `load_field` at offset 8, then the binding's slot. |

An environment is a heap cell made by `jsn_environment_create(parent, count)` when a scope with captured bindings opens: a header, the parent environment at offset 8 and then one slot per captured binding. A function that reads captured bindings from outside gets its closure's environment from `jsn_function_environment(callee)` in its prologue. A `let`, `const` or `class` binding starts as the empty value, and a read that finds it empty calls `jsn_throw_uninitialized`.

### Calls and operators

An operation becomes `call_runtime`. A binary operator evaluates both operands into slots and calls `jsn_add`, `jsn_subtract` and so on. A JavaScript call evaluates the callee and `this`, evaluates the arguments into consecutive slots, puts the count and the address of the first slot in two more slots, and calls `jsn_call(callee, this, count, pointer)`. The runtime handles every kind of callee in one place: compiled functions, native built-ins, bound functions, proxies and class constructors.

- **The callee's `this`.** `lower_callee` in `lower-expressions.zig` gives a member callee's object as `this`. A parenthesized optional chain that ends in a member, as in `(a?.b)()`, keeps the chain's Reference, so `__lower_callee_chain` evaluates the chain as a callee with its own short-circuit label and gives `a` as `this`, or undefined for both the callee and `this` when the chain stops at null or undefined. Any other callee is called with `this` undefined.
- **Property references.** `evaluate_reference` in `lower-references.zig` evaluates an assignment target's object and key and keeps a computed key as its value. A plain write, `o[k] = v`, leaves the key to `jsn_set_property`, which checks the base and converts the key after the right-hand side, as PutValue does. A reference read and then written, in a compound assignment, an update or a logical assignment, converts an ordinary computed key first with `jsn_reference_key(base, key)`, which throws the TypeError for a null or undefined base before the key's `toString` runs and then converts the key once, as GetValue does, so the read and the write that follow use the same key. V8 converts the key again for the write, so a key whose `toString` counts its calls sees one call in jsn and two in node; jsn keeps the specification's order. A super property's key is converted by each access.
- **Function names.** `target_name` names a function or class that an assignment's right-hand side defines after the target only when the target is a plain name: `(f) = function () {}` names no function, since a parenthesized target is no IdentifierRef.

Every compiled function has the same signature as a native built-in, so the runtime calls both the same way:

```
fn (runtime, callee, this, argument_count, arguments, new_target) callconv(.c) u64
```

### Exceptions

A runtime function that throws stores the thrown value in the runtime state and returns the exception value. Lowering gives every call that can throw the current handler as its `on_exception` label. A call that cannot throw, such as `jsn_function_create`, has none.

- **No `try` around.** The handler is the throw label, which returns the exception value to the caller.
- **`try` with `catch`.** The handler inside the `try` block is the catch label. The catch clause starts with `jsn_catch`, which takes the pending value out of the runtime state.
- **`try` with `finally`.** Lowering pushes a `finally` **control entry** with two slots: a completion number and the thrown value. Falling off the end sets the number to 0, a throw goes to a label that calls `jsn_catch_completion` and sets it to 1, and each `break`, `continue` or `return` that leaves through the `finally` block gets a number from 2 up. After the `finally` block's code, branches on the number rethrow with `jsn_rethrow`, go on with the exit that number stands for, or fall through.

`emit_exit` sends a `break`, `continue` or `return` through each control entry it leaves, innermost first: through each `finally` block, and through each `for-of` loop, whose iterator it closes with `jsn_iterator_close`. A destructuring pattern or a `for-of` loop that ends abruptly, by a throw or by a generator's `return()` reaching it, closes its iterator with `jsn_iterator_close_completion` (`emit_close_on_throw` in `lower-patterns.zig`), which gets the completion `jsn_catch_completion` saved: after a throw, IteratorClose ignores what `return` throws, but after a return completion it throws what `return` throws, or a TypeError when `return` gives no object. The control entries are loops, switches, labelled blocks, `finally` blocks and iterators.

### Functions and closures

`compile_function` compiles each function, arrow function, method, getter, setter and class constructor into an IR function of its own and writes its `FunctionInfo` record as a data blob:

| Offset | Field | What it holds |
| --- | --- | --- |
| 0 | `code_address` | The function's machine code, filled in by the linker. |
| 8 | `kind` | Normal, arrow, method, getter, setter, generator, async, class constructor and so on. |
| 12 | `flags` | Strict, simple parameters, uses `arguments`. |
| 16 | `length` | The expected argument count. |
| 20 | `name_length` | The byte length of the name that follows the record. |
| 24 | `module_index` | The module's index in load order, filled in by the linker. |
| 32 | `source_address` | The module's source text, for `Function.prototype.toString`. Lowering never embeds a module's source, so it is always 0 and `toString` gives a placeholder. |
| 40 | `source_start` and `source_length` | Where the function's source text is in the module's. |

The prologue, from `emit_prologue`, reads the closure environment if the function needs it, opens the function's scope, keeps `this`, `new.target`, the home object and the function itself where its arrow functions can read them, creates the `arguments` object, binds the parameters with their defaults, patterns and rest, opens the body scope and creates the hoisted functions. A derived class constructor starts with `this` empty until `super(...)` runs. `lower_super_call` lowers `super(...)` as SuperCall orders it: `jsn_super_call` (or `jsn_super_call_spread`) constructs with the active function's parent and gives the new object, the code then throws the ReferenceError "Super constructor may only be called once" when `this` is bound already, binds `this`, and only then calls `jsn_initialize_fields(active function, this)`, which runs the class's field initializers. So a second `super()` throws without running the initializers again, and an initializer that throws leaves `this` bound.

Where a function is defined, `emit_closure` loads the address of its `FunctionInfo` blob and calls `jsn_function_create(info, environment, home object)`.

Generators, async functions, async generators and module bodies with top-level `await` are lowered like any other function. The runtime runs their code on a coroutine, and `yield` and `await` are runtime calls (`jsn_yield`, `jsn_await`) that switch stacks, so lowering needs no state machine. A generator's prologue runs at its first `next()`.

### Module-local ids

Every function, data and global id in a lowered module counts from 0 within the module. The linker gives each module a base for each kind and maps them:

- A function or data id is the module's base plus the local id.
- The first global ids of a module are its import bindings: the linker maps each to the cell of the binding it resolves to in the exporting module, so an import is the exporter's own cell and always sees its current value. The global ids after them are the module's base plus the rest.

Code that needs the module's index in load order, such as `import.meta` and `import()`, loads it from a data blob that the linker writes, because the index is known only once every module has loaded.

Program cells also cache values that compiled code makes once: each string constant (`jsn_string_constant`), BigInt literal and tagged template's object.

## The backends

The two backends have the same structure and the same interface:

- `append_function(gpa, buffers, function)` appends one function's code to a `CodeBuffers` and its relocations, with offsets from the start of the buffer. A load worker keeps one `CodeBuffers` for a whole module, so the buffers grow once and code generation allocates only while they grow.
- `generate_function` makes one function on its own, for the tests.

Generation is one linear pass. Each IR instruction becomes a fixed run of machine instructions over the frame slots. There is no register allocation: every value lives in its slot, and each instruction loads what it reads into a scratch register and stores what it writes back. Before each instruction, the backend reserves the most bytes any instruction can take (`instruction_size_max`), so the instruction is written with no allocation and no capacity check. Each jump is written with a displacement of 0 and recorded, and once every label has its place, a second pass over the recorded jumps fills in their displacements.

`linker.__compile_module_code_functions` runs the backend for the target's processor on each of a module's functions in turn, in the load worker, and turns each relocation's runtime function name into its address in the runtime image. A name the image does not export is a compile error.

### Calling convention

Compiled code and the runtime use the C calling convention of the processor:

| Processor | Convention | Arguments | Result |
| --- | --- | --- | --- |
| x86-64 | System V, on Linux, macOS and Windows alike, because the runtime image is compiled for it on every operating system. | `rdi`, `rsi`, `rdx`, `rcx`, `r8`, `r9` | `rax` |
| aarch64 | AAPCS64, on Linux and macOS. | `x0` to `x5` | `x0` |

Every runtime function takes at most six arguments, all in registers, so the backends never pass arguments on the stack. The compiled code uses only registers that no call keeps, besides the frame pointer and, on aarch64, the return address, which the prologue saves. So a compiled function saves no other register.

Compiled code keeps every value in a general-purpose register or a frame slot and never in a floating-point or vector register, which the garbage collector relies on, because its stack scan saves only the general-purpose registers ([garbage-collection.md](garbage-collection.md#native-stacks)).

### Frames and stack probes

Both backends give a function a frame of `frame_size(slot_count)`: 8 bytes a slot, rounded up to 16 so the stack pointer stays 16-byte aligned at every call.

A frame of 4 KiB or more is reserved one 4 KiB page at a time, touching each page in order: Windows commits its stack one guard page at a time, and on every system a runaway recursion must fault on the guard page below the stack rather than skip past it. A smaller frame is reserved with one subtraction.

Compiled code itself never checks how deep the stack is. The runtime checks before it runs a function's code (`stack_limit.check_stack`, called by `invoke_code` in `function.zig`), and throws a `RangeError` when the stack is nearly used up, as [stack-limits.md](stack-limits.md) explains.

### x86-64

```
push rbp
mov  rbp, rsp
sub  rsp, frame_size          ; or the probe loop for a frame of 4 KiB or more
mov  [rbp - frame_size + 0], rdi
mov  [rbp - frame_size + 8], rsi
...                            ; the six argument registers into slots 0 to 5
```

- **Slots.** Slot `i` is at `rbp - frame_size + 8 * i`. Each load and store uses the short form with an 8-bit displacement when it fits, and a 32-bit displacement otherwise.
- **Registers.** `rax` carries every value. `rcx` holds a second operand, such as the value of a `store_field` or a constant too large for an immediate, and `rdx` holds a field offset too large for a 32-bit displacement. `rbp` is the frame pointer, so the chain of frame pointers stays walkable.
- **Constants.** `mov eax, imm32` when the value fits in 32 unsigned bits, because it clears the upper half in half the bytes, otherwise `movabs rax, imm64`.
- **Addresses.** `lea rax, [rip + disp32]`, with an `x86_64_pc_relative_32` relocation, for a function, a data blob or a program cell. `address_of_slot` is `lea rax, [rbp + displacement]`.
- **Runtime calls.** Each argument slot is loaded into its argument register, then `call rel32` with an `x86_64_pc_relative_32` relocation to the runtime function, then `rax` is stored in the destination slot. A call that can throw then does `cmp rax, [rip + disp32]` against an 8-byte copy of the exception value placed after the function, 7 bytes in place of a 10-byte `movabs` and a `cmp`, and `je rel32` to the handler. The backend puts that constant after `int3` padding, 8-byte aligned, at the end of any function that needs it.
- **Branches.** The slot is loaded into `rax` and compared with the constant: `cmp rax, imm32` when the constant sign-extends from 32 bits, otherwise through `rcx`. Then `je rel32` or `jne rel32`. Every jump uses a 32-bit displacement, so any function body fits.
- **Return.** The slot is loaded into `rax`, then `leave` and `ret`.
- **Padding.** The linker pads each function with `int3` to a 16-byte boundary, where the processor fetches it best.

The biggest instruction is a `call_runtime` with six arguments and an exception check, 67 bytes. `instruction_size_max` is 80.

### aarch64

```
stp x29, x30, [sp, #-16]!
add x29, sp, #0
sub sp, sp, #frame_size       ; or the probe loop for a frame of 4 KiB or more
str x0, [sp, #0]
str x1, [sp, #8]
...                            ; the six argument registers into slots 0 to 5
```

- **Slots.** Slot `i` is at `sp + 8 * i`. A load or store uses the unsigned-offset form of `ldr` or `str`, which reaches 4095 words. A slot past that is reached through `x17`, with the address built from a constant and an add of the stack pointer.
- **Registers.** `x9` carries every value. `x10` and `x16` hold a second operand, and `x17` holds the address of a far slot. These are scratch registers no call keeps. `x29` is the frame pointer and `x30` the return address, both saved by the prologue. The code never touches `x18`, which macOS reserves.
- **Constants.** `movz` with the lowest 16 bits that are not zero, then a `movk` for each higher 16 bits that are not zero: one to four instructions.
- **Addresses.** `adrp x9, page` and `add x9, x9, :lo12:`, with an `aarch64_page_21` and an `aarch64_page_offset_12` relocation.
- **Runtime calls.** Each argument slot is loaded into `x0` to `x5`, then `bl` with an `aarch64_branch_26` relocation, then `x0` is stored in the destination slot. A call that can throw then loads the exception value into `x9`, does `cmp x0, x9`, `b.ne` over the next instruction and `b` to the handler.
- **Branches.** Every branch to a label is an unconditional `b`, which reaches 128 MiB either way, so any function body fits. A conditional branch compares the slot with the constant (`cmp x9, #imm` below 4096, otherwise through `x10`), then branches over the `b` on the opposite condition.
- **Return.** The slot is loaded into `x0`, then `add sp, x29, #0`, `ldp x29, x30, [sp], #16` and `ret`.

The biggest instruction is 48 instructions, a `call_runtime` with six far slots and an exception check. `instruction_size_max` is 192 bytes.

## The encoders

`x86-64-encoder.zig` and `aarch64-encoder.zig` encode each instruction form the backends, the startup routine and the tests use. Each function encodes one form and returns its bytes as a fixed-size array, such as `encode_load64_displacement8` or `encode_movz`. The opcodes and operand layouts are the ones Zig's own backends list: `src/codegen/x86_64/encodings.zon` for x86-64 and `src/codegen/aarch64/encoding.zig` for aarch64.

The `Register` enums list only the registers jsn's code uses, numbered as the instruction encoding numbers them. On x86-64 a register numbered 8 or above needs bit 3 of its number in a REX prefix, so the functions that take one either set it or assert that the register is below 8. On aarch64, register number 31 is the stack pointer in some fields and the zero register in others, so the functions whose field reads 31 as the zero register assert that their register is a numbered one.

The encoder tests compare each form's bytes with the encoding an assembler gives for the same instruction, written beside the test, as the tests of Zig's own encoders do. The backend tests do the same for whole functions, and check each instruction's code, each prologue size and each relocation.

## Relocations

A backend cannot know where anything will be placed, so each reference to a function, a data blob, a program cell or a runtime function becomes a `Relocation`: the offset of the field or instruction, a `RelocationKind` and the `Target`. The linker places everything, then `linker.patch_relocation` writes each address:

| Kind | Instruction | What the linker writes |
| --- | --- | --- |
| `x86_64_pc_relative_32` | `call rel32`, `lea reg, [rip + disp32]` | The target less the address just after the 4-byte field. |
| `aarch64_branch_26` | `bl` | The target less the instruction's address, in words, in the low 26 bits. |
| `aarch64_page_21` | `adrp` | The difference between the 4 KiB pages of the target and the instruction, split into the instruction's two immediate fields. |
| `aarch64_page_offset_12` | The `add` after an `adrp` | The low 12 bits of the target. |

These reaches set the size limits of an executable, which `linker.check_size_limits` enforces as a compile error at the module that crosses them:

| Processor | Limit | Why |
| --- | --- | --- |
| x86-64 | The whole image within 2 GiB. | Every call and reference is a 32-bit signed displacement. |
| aarch64 | The code from the startup stub to the end of the runtime's code within 128 MiB. The read-only data comes before the stub, so it does not count. | `bl` reaches 128 MiB either way. |
| aarch64 | The whole image within 4 GiB. | `adrp` reaches 4 GiB either way. |

## Tests

- `ir.test.zig` checks `is_valid_function`.
- Each `lower-*.test.zig` lowers small programs. `lower-fixture.test.zig` parses a module held in memory, lowers it, checks every function with `is_valid_function` and prints the IR as text, so a test can compare it with what it expects or look for the runtime calls it should make.
- `x86-64-encoder.test.zig` and `aarch64-encoder.test.zig` check each instruction form against an assembler's bytes.
- `x86-64-backend.test.zig` and `aarch64-backend.test.zig` check each IR instruction's code, the prologues and their stack probes, the relocations, that generation is deterministic and that every allocation failure is handled.
- The smoke tests run every example compiled for the machine the test runs on, so each backend runs on its own CI runners, and `scripts/test-targets.sh` checks the executables of every target ([testing.md](testing.md)).
