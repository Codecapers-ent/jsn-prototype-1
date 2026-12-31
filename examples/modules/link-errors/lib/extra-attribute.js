//
// Imports loaded-first.js with an attribute other than `type`, which node's loader refuses unless it has
// loaded loaded-first.js already.
//

import { position } from "./loaded-first.js" with { mode: "fast" }

console.log(`extra-attribute.js runs with ${position}`)
