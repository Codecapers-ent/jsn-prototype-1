//
// Runs a small app split across nested folders. Modules import each other with ./, ../ and
// longer paths that go up and back down, and each module runs once, after the modules it imports.
//

import { runApp } from "./src/app.js"
import { padRight } from "./src/util/text/pad.js"

console.log("nested-folders.js runs")
runApp()
console.log(`[${padRight("end", 6)}]`)
