//
// Imports a file whose name has an escaped slash, so it fails to load.
//

import "./two%2Fparts.js"

console.log("never printed")
