// Behaviour: importing a .toml file
//
// The default import is the parsed data, and its top-level keys are named exports.
//

import table, { title } from "./data/table.toml"

console.log(JSON.stringify(table), title)
