// String export names
//
// Exports and imports under names that are string literals, which ES2022 allows.
//

import { "a name with spaces" as spaced, "😀" as emoji } from "./lib.js"
import * as ns from "./lib.js"

console.log(spaced, emoji, ns["a name with spaces"])
