// Re-exports: export *, export { } from and export * as
//
// Imports names that a module passes on from others without importing them itself.
//

import { one, two, renamed, inner, defaultOfOther } from "./hub.js"

console.log(one, two, renamed, inner.three, defaultOfOther)
