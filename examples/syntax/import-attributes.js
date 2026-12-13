// Import attributes after `with` on imports, re-exports and dynamic imports.
import data from "./data.json" with { type: "json" }
import config from "./config.json" with { "type": "json" }
import "./style.css" with { type: "css", }
import * as all from "./all.json" with { type: "json", other: "value" }
import { named } from "./named.js" with {}
export { item } from "./item.json" with { type: "json" }
export * from "./star.js" with { type: "json" }
export * as starNamed from "./star-named.js" with { type: "json" }
const dynamic = import("./dynamic.json", { with: { type: "json" } })
const options = import("./options.js", options,)
