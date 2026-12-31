//
// Imports a URL with a scheme that node does not load, so it fails to load.
//

import "https://example.com/module.js"

console.log("never printed")
