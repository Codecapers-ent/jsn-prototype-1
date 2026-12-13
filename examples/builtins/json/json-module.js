//
// An import with the attribute type "json" loads a JSON file as a module whose default export is
// the parsed value, and every import of the same file gets the same object.
//

import settings from "./json-module-data.json" with { type: "json" }
import again from "./json-module-data.json" with { type: "json" }

console.log(settings.name, settings.version, settings.features.join(","))
console.log(settings.limits.maximum, settings.limits.ratio, settings.enabled, settings.missing)
console.log(settings === again, Array.isArray(settings.features), typeof settings)
const module = await import("./json-module-data.json", { with: { type: "json" } })
console.log(module.default === settings, Object.keys(module).join(","))
