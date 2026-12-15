// Evaluation order
//
// Modules run depth first, each after the modules it imports and each only once.
//

import "./a.js"
import "./b.js"
import "./a.js"

console.log("main")
