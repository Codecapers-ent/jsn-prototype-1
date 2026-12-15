// Default exports of a function, a class and an expression
//
// Imports each kind of default export, and a default import beside named imports.
//

import fn from "./function.js"
import Klass from "./class.js"
import value, { extra } from "./expression.js"
import { default as again } from "./expression.js"

console.log(fn(), fn.name, new Klass().kind, Klass.name, value, extra, again === value)
