// An ES module by its extension, though the folder is CommonJS.
import type { Shape } from "./shapes.ts";

export function largest<T extends Shape>(shapes: readonly T[]): T {
  return shapes.reduce((best, shape) =>
    shape.width * shape.height > best.width * best.height ? shape : best,
  );
}
