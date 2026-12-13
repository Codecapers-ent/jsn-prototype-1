# gen-unicode-case.mjs

Generates `src/runtime/unicode-case-tables.zig`, the case mapping tables used by
`src/runtime/unicode-case.zig` (String.prototype.toUpperCase/toLowerCase and the regexp
Canonicalize).

    node scripts/gen-unicode-case.mjs > src/runtime/unicode-case-tables.zig

It enumerates every code point with node's own `toUpperCase`/`toLowerCase` (so the Unicode
version is node's), keeps single code point mappings as delta ranges (stride 1 or 2) and
multi code point mappings (SpecialCasing unconditional: ß, ŉ, ligatures, İ) as a special list,
builds simple case folding classes from the single code point mappings and checks each class
with `/iu`, and dumps the Cased and Case_Ignorable properties (for Final_Sigma) as ranges.
Rerun it after a node upgrade, then `zig test src/runtime/unicode-case.zig`.
