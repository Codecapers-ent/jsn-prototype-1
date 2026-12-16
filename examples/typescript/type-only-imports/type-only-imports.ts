//
// Uses type-only imports and exports, which jsn erases: `import type` with named and namespace
// bindings, `export type { }` and `export { type X }` beside the names a module keeps exporting.
// The imported module is never loaded, so its `console.log` never runs here.
//

import type { Shape, Size } from "./shapes.js";
import type * as shapes from "./shapes.js";

type Labelled = { label: string };

function describe(shape: Shape, size: Size): string {
    return `${size} ${shape.name} with ${shape.sides} sides`;
}

const square: shapes.Shape = { name: "square", sides: 4 };
const tag: Labelled = { label: "only types" };

export type { Labelled };
export { type Labelled as Tag, describe };
console.log(describe(square, "large"), tag.label);
