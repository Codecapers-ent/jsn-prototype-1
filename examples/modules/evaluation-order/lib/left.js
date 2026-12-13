//
// The first import of order.js. It imports shared.js with a ./ path.
//

import { record } from "./shared.js"

console.log(`left.js runs after shared.js, record() = ${record()}`)
