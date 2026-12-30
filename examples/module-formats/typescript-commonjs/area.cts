// CommonJS by its extension, with types imported and exported beside `module.exports`.
import type { Shape } from "./shapes.ts";

export type Unit = "cm" | "m";
export declare const neverMade: Shape;

module.exports.area = (shape: Shape, unit: Unit = "cm"): string =>
  `${shape.width * shape.height} ${unit}²`;
