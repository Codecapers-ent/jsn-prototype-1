// Behaviour: importing .yaml and .yml files
//
// The default import is the parsed data.
//

import first from "./data/list.yaml"
import second from "./data/short.yml"

console.log(JSON.stringify([first, second]))
