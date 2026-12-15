// path.resolve and path.relative against the current directory, which both node and the
// executable run from: this example's folder.

import path from "node:path"
import { resolve, relative, sep } from "node:path"

const here = resolve()
console.log(here === resolve("."), path.basename(here), resolve("a", "b") === here + sep + "a" + sep + "b")
console.log(relative(here, resolve("x/y")).split(sep).join("/"), path.isAbsolute(here))
console.log(path.dirname(resolve("..", "path")) === path.dirname(here))
