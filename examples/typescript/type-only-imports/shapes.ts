//
// A module of types and one value, which type-only-imports.ts imports only as types, so node and
// jsn never load it from there. Run on its own, it prints its value.
//

export interface Shape {
    name: string;
    sides: number;
}

export type Size = "small" | "large";

export const default_size: Size = "small";

type Hidden = { id: number };
const hidden: Hidden = { id: 1 };

export type { Hidden };
export { type Hidden as Secret, hidden };
console.log(default_size, hidden.id);
