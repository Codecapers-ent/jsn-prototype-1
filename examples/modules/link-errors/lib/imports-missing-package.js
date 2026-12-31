//
// Imports a package that no node_modules folder holds, so it fails to load.
//

import "no-such-package"

console.log("never printed")
