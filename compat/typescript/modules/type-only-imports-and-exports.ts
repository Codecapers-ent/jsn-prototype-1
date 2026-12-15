// Type-only imports and exports, and inline type modifiers
//
// Modules: `import type` and `export type` are erased, so the module they name is never loaded.

import type { Missing } from "./this-module-does-not-exist.js"
import { type Unused } from "./this-module-does-not-exist-either.js"

export type Point = { x: number; y: number }
export interface Named { name: string }
export const origin: Point = { x: 0, y: 0 }

const value: Missing | Unused | undefined = undefined
console.log(origin.x, origin.y, value)
