//
// Imports from modules that use every export form, with every import form: default, named,
// renamed, string names, namespace, default with named, default with namespace, an empty list and
// a bare import, and prints what each import binds.
//

import "./lib/side-effect.js"
import {} from "./lib/default-expression.js"
import {
  pi,
  version,
  legacy,
  add as plus,
  upTo,
  later,
  Tag,
  width,
  tall,
  first,
  third,
  rest,
  external,
  alias,
  "b c" as spaced,
  "🙂" as smiley,
} from "./lib/named.js"
import greet from "./lib/default-function.js"
import Point from "./lib/default-class.js"
import answer from "./lib/default-expression.js"
import anonymousFunction from "./lib/default-anonymous-function.js"
import AnonymousClass from "./lib/default-anonymous-class.js"
import double from "./lib/default-arrow.js"
import settings, { language } from "./lib/default-from-list.js"
import { default as greetAgain } from "./lib/default-function.js"
import reexportedDefault, * as reexports from "./lib/reexports.js"
import * as named from "./lib/named.js"

console.log(`named exports: ${pi} ${version} ${legacy} ${plus(2, 3)}`)
console.log(`generator export: ${[...upTo(3)].join(",")}`)
console.log(`class export: ${new Tag("label").name}`)
console.log(`destructured exports: ${width} ${tall} ${first} ${third} ${rest.join("+")}`)
console.log(`one binding under two names: ${external === alias}`)
console.log(`string export names: ${spaced} / ${smiley}`)
console.log(`default function: ${greet("world")} (named ${greet.name})`)
console.log(`default class: ${new Point(1, 2)} (named ${Point.name})`)
console.log(`default expression: ${answer}`)
console.log(`anonymous default function: ${anonymousFunction()} (named ${anonymousFunction.name})`)
const anonymousInstance = new AnonymousClass()
const anonymousDescription = anonymousInstance.describe()
console.log(`anonymous default class: ${anonymousDescription} (named ${AnonymousClass.name})`)
console.log(`default arrow function: ${double(21)} (named ${double.name})`)
console.log(`default from an export list: ${settings.theme}, with ${language}`)
console.log(`default imported by name: ${greetAgain === greet}`)
console.log(`re-exported default: ${reexportedDefault === greet}`)
const reexportedNames = [reexports.add(1, 1), reexports.PI, reexports.Point === Point]
console.log(`re-exported names: ${reexportedNames.join(" ")}`)
console.log(`re-exported string names: ${reexports["x y"]} / ${reexports.fromString}`)
console.log(`export * names: ${reexports.extra} ${reexports.shout("loud")}`)
console.log(`export * leaves out the default of more.js: ${reexports.default === greet}`)
console.log(`export * as: ${reexports.namedNamespace === named} ${reexports.namedNamespace.pi}`)
console.log(`own export beside re-exports: ${reexports.own}`)
console.log(`namespace keys: ${JSON.stringify(Object.keys(named))}`)
console.log(`async export: ${await later("awaited")}`)
