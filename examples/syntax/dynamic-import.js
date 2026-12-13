// `import()` and `import.meta`.
import("./module.js")
import(specifier)
import(`./${name}.js`)
import("./a.js").then(module => module.default)
const loaded = await import("./b.js")
import("./c.js", options)
import("./d.js",)
x = import.meta
x = import.meta.url
x = import.meta["resolve"]("./e.js")
import.meta.custom = 1
new URL("./f.js", import.meta.url)
async function load() { return import("./g.js") }
