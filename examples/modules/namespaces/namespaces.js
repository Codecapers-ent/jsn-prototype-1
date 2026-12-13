//
// Inspects module namespace objects: their keys in sorted order, the Module tag, a null
// prototype, properties that stay but cannot be changed or deleted, and which names export *
// brings in when modules export the same name.
//

import * as star from "./lib/star.js"
import * as alpha from "./lib/alpha.js"

console.log(`keys: ${JSON.stringify(Object.keys(star))}`)
console.log(`the ambiguous name both is left out: ${"both" in star}`)
console.log(`the own declaration wins: ${star.overridden}`)
console.log(`two paths to one binding are fine: ${star.onlyAlpha}`)
console.log(`export * leaves out default: ${"default" in star}, but alpha has it: ${alpha.default}`)
console.log(`toStringTag: ${star[Symbol.toStringTag]}`)
console.log(`Object.prototype.toString: ${Object.prototype.toString.call(star)}`)
console.log(`prototype is null: ${Object.getPrototypeOf(star) === null}`)
console.log(`extensible: ${Object.isExtensible(star)}`)
console.log(`sealed: ${Object.isSealed(star)}, frozen: ${Object.isFrozen(star)}`)
const descriptor = Object.getOwnPropertyDescriptor(star, "onlyBeta")
const flagNames = ["writable", "enumerable", "configurable"]
const flags = flagNames.map((flag) => `${flag} ${descriptor[flag]}`)
console.log(`descriptor of onlyBeta: ${flags.join(", ")}`)
const ownKeys = Reflect.ownKeys(alpha).map((key) => String(key))
console.log(`Reflect.ownKeys ends with the tag symbol: ${JSON.stringify(ownKeys)}`)
console.log(`JSON.stringify: ${JSON.stringify(alpha)}`)
const forInKeys = []
for (const key in alpha) {
  forInKeys.push(key)
}
console.log(`for in: ${forInKeys.join(", ")}`)
for (const [label, action] of [
  ["assigning a property", () => {
    star.onlyAlpha = "changed"
  }],
  ["adding a property", () => {
    star.added = true
  }],
  ["deleting a property", () => {
    delete star.onlyAlpha
  }],
  ["defining a property", () => {
    Object.defineProperty(star, "onlyAlpha", {
      value: "changed",
    })
  }],
]) {
  try {
    action()
    console.log(`${label} worked`)
  } catch (error) {
    console.log(`${label} throws a ${error.name}`)
  }
}
console.log(`deleting a missing name works: ${delete star.missing}`)
console.log(`Reflect.set returns false: ${Reflect.set(star, "onlyAlpha", 1)}`)
const sameValue = Reflect.defineProperty(star, "onlyAlpha", {
  value: "only in alpha.js",
  writable: true,
  enumerable: true,
  configurable: false,
})
console.log(`redefining with the same value works: ${sameValue}`)
