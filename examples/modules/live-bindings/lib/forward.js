//
// Passes on the counter of counter.js under a new name. The re-export stays live too.
//

export { count as forwardedCount } from "./counter.js"
