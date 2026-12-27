// Behaviour: importing .jsonc and .json5 files
//
// The default import is the parsed data, with comments and trailing commas allowed.
//

import commented from "./data/commented.jsonc"
import five from "./data/five.json5"

console.log(JSON.stringify([commented, five]))
