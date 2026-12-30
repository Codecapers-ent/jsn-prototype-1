import type { Shape } from "./shapes.ts";
import type { Sizes } from "./detected/sizes.ts";

const { area }: { area(shape: Shape, unit?: "cm" | "m"): string } = require("./area.cts");
const { largest } = require("./largest.mts") as { largest(shapes: Shape[]): Shape };
const { sizes, isCommonJs }: { sizes: Sizes; isCommonJs: boolean } = require("./detected/sizes.ts");

export type Named = Pick<Shape, "name">;

const shapes: Shape[] = Object.entries(sizes).map(([name, [width, height]]) => ({
  name,
  width,
  height,
}));

function describe({ name }: Named, text?: string): string {
  return text === undefined ? name : `${name}: ${text}`;
}

for (const shape of shapes) {
  console.log(describe(shape, area(shape)));
}
console.log("largest", describe(largest(shapes)), area(largest(shapes)!, "m"));
console.log(isCommonJs, require.main === module, typeof exports);
