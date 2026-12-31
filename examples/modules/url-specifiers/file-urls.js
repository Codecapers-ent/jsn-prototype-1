//
// Names one file in every form of URL an import can: a relative path with escaped letters, a path with
// a query or a fragment, and a file: URL worked out as the program runs. The path of a specifier is
// the path of a URL, so an escaped character stands for the character.
//

import { counter } from "./lib/counter.js"
import { counter as escaped } from "./lib/%63ounter.js"
import { counter as dotted } from "./lib/%2e%2e/lib/counter.js"

console.log("file-urls.js starts")
console.log(`one module through escaped letters: ${counter === escaped}`)
console.log(`one module through escaped dots: ${counter === dotted}`)

const url = new URL("./lib/counter.js", import.meta.url)
const byUrl = await import(url.href)
console.log(`one module through a file: URL: ${counter === byUrl.counter}`)
const byObject = await import(url)
console.log(`one module through a URL object: ${counter === byObject.counter}`)

try {
  await import(new URL("./lib/no-such-file.js", import.meta.url).href)
  console.log("never printed")
} catch (error) {
  console.log(`a file: URL of no file: ${error.name} ${error.code}, url ending ${error.url.split("/").at(-1)}`)
}

try {
  await import("file://a%20host%/lib.js")
  console.log("never printed")
} catch (error) {
  console.log(`a file: URL with a broken host: ${error.name} ${error.code}`)
}
