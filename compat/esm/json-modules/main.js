// JSON modules
//
// A JSON file imported with { type: "json" } gives its value as the default export, the same
// object on each import.
//

import data from "./data.json" with { type: "json" }
import again from "./data.json" with { type: "json" }

console.log(data.name, data.list.length, data === again)
