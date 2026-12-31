//
// Imports a built-in module that node does not have, so it fails to load.
//

import "node:no-such-module"

console.log("never printed")
