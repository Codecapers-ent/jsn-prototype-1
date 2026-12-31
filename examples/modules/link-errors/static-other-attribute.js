//
// Imports a module with an import attribute other than `type`, which node's loader refuses with
// ERR_IMPORT_ATTRIBUTE_UNSUPPORTED before any module runs. Of two it names the first by its key.
//

import * as source from "./lib/first-source.js" with { speed: "slow", mode: "fast" }

console.log(`never printed: ${typeof source}`)
