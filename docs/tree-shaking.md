# Tree shaking the runtime

A generated executable holds the program's machine code and the whole runtime library for its
processor. Measured over the 628 example entry files the smoke tests cover, x86_64 executables
average 3.39 MB, with a median of 3.32 MB and a range of 3.31 MB to 4.66 MB. The runtime
library file itself is 3.29 MB, about 2.07 MB of code and 0.84 MB of read-only data, and a
hello-world program is 3.31 MB. The program's own code is a small part of every executable.

Tree shaking removes the runtime functions and data a program cannot reach, so a small program
gets a small executable. This doc is the design for that work. It comes after Node.js
compatibility, because the set of native Node modules changes what a program can reach, and it
is a designed part of the linker, not an addition bolted onto the side of it.

## Why the runtime is whole today

`zig build` compiles `src/runtime` into one position-independent ELF library file per
processor. The linker reads that image's program headers, symbol table and relocations, places
its loadable segments whole in the output, and finds each `jsn_` function the generated code
names in the symbol table. [how-it-works.md](how-it-works.md) and
[executables.md](executables.md) explain the layout in full.

Two properties keep the whole image in every executable:

- The linker copies segments. It resolves no symbols inside the image and drops no sections,
  because the image arrives already linked.
- Startup registers every built-in, global and native Node module, so from the entry point
  nearly every runtime function is reachable. Section garbage collection inside the image
  build, on its own, keeps nearly everything.

## The design

The runtime library becomes relocatable object code with one section per function and one per
data item, and jsn's linker does the shaking while it links a program:

```mermaid
flowchart LR
    objects["Runtime objects<br/>one section per function and data item"]
    roots["Roots<br/>entry, jsn_ calls, reachable globals,<br/>imported native modules"]
    walk["Reachability walk<br/>symbols and relocations"]
    layout["Layout<br/>reachable sections only"]
    executable["Executable"]
    objects --> walk
    roots --> walk
    walk --> layout --> executable
```

1. **Object form.** `zig build` compiles the runtime into an archive of relocatable objects per
   processor, with function sections and data sections, installed in the `lib` folder beside
   the compiler as the library file is today. The compiler still holds no runtime code, and a
   missing library still ends the compile with an error naming the path.
2. **Roots.** The walk starts from `jsn_runtime_start`, every `jsn_` function the generated
   code names, the registration entry for each native Node module the program imports, and the
   built-in areas the program can reach. A part with no path from a root is left out.
3. **Reachability.** The linker reads each object's symbol table and relocations, follows
   references from section to section, and marks the reachable set. This is the same work a
   conventional linker does with section garbage collection; the Zig compiler's own linking
   code is the reference for section layout, symbol resolution and relocation handling on both
   processors.
4. **Layout and relocation.** Reachable sections are placed with the program's code and data,
   addresses are assigned, and every relocation is applied for the address chosen, for ELF,
   Mach-O and PE outputs alike. The executable holds no symbol table for the shaken runtime
   beyond what the output format needs.
5. **Registration follows the roots.** Startup registers only the built-in areas and native
   Node modules the walk kept. Registration tables are per-area sections, so an area the walk
   drops takes its registration entry with it.

## What can be shaken, and what cannot

The roots decide the saving, and JavaScript reachability is wide. From `globalThis`, a
literal's constructor, `Reflect` and the prototype chains, a program can reach nearly every
built-in area at run time, so the core language runtime stays in every executable. The parts
with a provable boundary are:

| Part | When it is left out |
| --- | --- |
| A native Node module | The program never imports it, statically or through a literal dynamic import |
| Intl and its locale data | Nothing in the program references `Intl` and `globalThis` does not escape |
| Temporal and its data | Nothing in the program references `Temporal` and `globalThis` does not escape |
| A `jsn_` export | The generated code never names it and no kept section references it |

Where the compiler cannot prove a part unreachable, the part stays. A shaken executable must
behave exactly as an unshaken one, on every platform, including error messages and the order
of keys on the global object.

## Proving it

Performance tests cover tree shaking the way [performance.md](performance.md) covers compile
time, with programs at both ends of the scale:

- A hello-world program and a program using a few built-ins, with executable size targets well
  under the whole-runtime size, proving unused code is shaken out.
- A program importing several native Node modules and using Intl, proving the parts it needs
  are present and its size grows only by those parts.
- Compile time for the reachability walk and layout, held to a target so shaking does not slow
  the compiler down.
- The full smoke suite and compatibility checks unchanged, proving behaviour did not move.

Sizes are printed by the smoke tests, so the average executable size across the examples is
visible on every run and a regression shows up as a number, not an opinion.
