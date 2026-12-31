//
// Counts how many times it runs. node's loader keeps a module for each `type` import attribute, and
// takes any type for a TypeScript file, so each type runs it again.
//

const runs: { counted?: number } = globalThis as { counted?: number }
runs.counted = (runs.counted ?? 0) + 1

export const run: number = runs.counted

console.log(`counted.ts runs: ${run}`)
