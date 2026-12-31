//
// Imports one file by URLs that differ in their query or their fragment. Each URL is a module of its
// own for an ES module, as in node: it runs again, and its import.meta.url has the query and the
// fragment. A JSON file gives a value for each URL, and a CommonJS module runs once.
//

import { number } from "./lib/instance.js"
import { number as withQuery } from "./lib/instance.js?one"
import { number as withQueryAgain } from "./lib/instance.js?one"
import { number as withFragment } from "./lib/instance.js#one"
import { number as withBoth } from "./lib/%69nstance.js?one#two"
import { number as withEmpty } from "./lib/instance.js?"
import shared from "./lib/shared.cjs"
import * as sharedWithQuery from "./lib/shared.cjs?one"
import data from "./lib/data.json" with { type: "json" }
import dataWithQuery from "./lib/data.json?one" with { type: "json" }
import typed from "./lib/typed.ts"
import typedWithQuery from "./lib/typed.ts?one"
import typedWithBoth from "./lib/typed.ts?one" with { type: "any" }
import { plainUrl, url } from "./lib/names-itself.js?one"

console.log(number, withQuery, withQueryAgain, withFragment, withBoth, withEmpty)
console.log(`one CommonJS module: ${shared === sharedWithQuery.default}, one JSON object: ${data === dataWithQuery}`)

const literal = await import("./lib/instance.js?later")
const computed = await import("./lib/instance" + ".js?later")
console.log(literal.number, computed === literal, import.meta.resolve("./lib/instance.js?later").split("/").at(-1))
console.log(new Set([typed, typedWithQuery, typedWithBoth]).size, plainUrl(), url.split("/").at(-1))
const computedTyped = await import("./lib/typed" + ".ts?one", { with: { type: "any" } })
console.log(computedTyped.default === typedWithBoth)
const computedShared = await import("./lib/shared" + ".cjs?one")
console.log(computedShared === sharedWithQuery, computedShared.default === shared)
await import("./lib/instance.js?source").then(() => import.source("./lib/instance.js?source")).catch((error) => {
  console.log(error.code, error.message.includes("instance.js?source"))
})
await import("./lib/instance.js?later", { with: { type: "json" } }).catch((error) => {
  console.log(error.code, error.message.includes("instance.js?later"))
})
