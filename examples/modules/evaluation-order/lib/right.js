//
// The second import of order.js. It imports shared.js with a path that leaves the folder and
// comes back, and imports deep/bottom.js, which imports shared.js again.
//

import { record } from "../lib/shared.js"
import "./deep/bottom.js"

console.log(`right.js runs after deep/bottom.js, record() = ${record()}`)
