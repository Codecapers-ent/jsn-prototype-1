//
// Prints the order in which a graph of modules runs: each module runs after every module it
// imports, in the order of its import declarations, and a module imported many times, through
// paths written in different ways, runs once. The import declarations are spread through the
// file, and they still all run before any statement of this module.
//

console.log("order.js runs last, after all its imports")

import "./lib/left.js"

import { record } from "./lib/shared.js"

console.log(`order.js: record() = ${record()}`)

import "./lib/right.js"
import "./lib/left.js"
