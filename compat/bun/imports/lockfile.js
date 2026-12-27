// Behaviour: importing a bun.lock file
//
// A bun.lock file is read as JSON with comments.
//

import lock from "./data/bun.lock"

console.log(lock.lockfileVersion, Object.keys(lock.packages).join())
