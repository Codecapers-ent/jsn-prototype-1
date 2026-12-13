// Re-exports both languages with export * and settles the conflict with an explicit export.
export * from "./english.js"
export * from "./french.js"
export { shared as englishShared } from "./english.js"
export const own = "own export"
