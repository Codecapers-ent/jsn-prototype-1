//
// Imports a JSON file without `with { type: "json" }`, which node's loader refuses with
// ERR_IMPORT_ATTRIBUTE_MISSING before any module runs.
//

import "./lib/second-source.js"
import settings from "./lib/value.json"

console.log(`never printed: ${settings.value}`)
