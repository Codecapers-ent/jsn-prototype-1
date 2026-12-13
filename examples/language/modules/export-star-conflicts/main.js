// Shows that an ambiguous export * name is left out of the namespace while the rest come through.
import * as words from "./words.js"
import { hello, bonjour, englishShared } from "./words.js"

console.log(hello, bonjour, englishShared)
console.log(Object.keys(words).join(","))
console.log("ambiguous name present:", "shared" in words)
