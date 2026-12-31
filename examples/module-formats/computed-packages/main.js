//
// Imports with specifiers worked out as the program runs that name packages, and what the "exports",
// "imports" and "main" fields of a package.json map them to. Each module that loads is in the program
// because a literal import names it too. What node's resolver refuses rejects with node's error.
//
import "toolbox"
import "toolbox/tools/hammer"
import "plain-main"
import "plain-main/other.js"
import "@scope/kit"
import "#inside"
import "#lib/helper"

const folder = import.meta.dirname

//
// Prints the default export of the module `specifier` names, or the error of its import().
//
async function report(specifier) {
  try {
    const namespace = await import(specifier)
    console.log(`${specifier}: ${namespace.default}`)
  } catch (error) {
    const message = error.message.replaceAll(folder, "...").replaceAll("\\", "/")
    console.log(`${specifier}: ${error.name} ${error.code}: ${message}`)
  }
}

const specifiers = [
  "toolbox",
  "toolbox/tools/hammer",
  "toolbox/list",
  "plain-main",
  "plain-main/other.js",
  "@scope/kit",
  "#inside",
  "#lib/helper",
  "#toolbox",
  "computed-packages/own",
  "toolbox/tools/secret",
  "toolbox/lib/index.js",
  "toolbox/outside",
  "toolbox/gone",
  "toolbox/number",
  "toolbox/tools/../secret",
  "plain-main/other",
  "@scope",
  "@scope/kit/kit.js",
  "@scope/missing",
  "broken-map",
  "computed-packages",
  "#missing",
  "#",
  ".hidden",
]
for (const specifier of specifiers) {
  await report(specifier)
}

//
// Prints the URL import.meta.resolve gives for `specifier`, whether the program holds the module or
// not, or its error.
//
function resolve(specifier) {
  try {
    const url = import.meta.resolve(specifier)
    console.log(`resolve ${String(specifier)}: ${url.replace(folderUrl, "...")}`)
  } catch (error) {
    const message = error.message.replaceAll(folder, "...").replaceAll("\\", "/")
    console.log(`resolve ${String(specifier)}: ${error.name} ${error.code}: ${message}`)
  }
}

const folderUrl = new URL(".", import.meta.url).href.slice(0, -1)
for (const specifier of [
  ...specifiers,
  "./lib",
  "./lib/",
  "./lib/no-such-file.js",
  "./lib/../own.js?a b#c",
  "./a%2fb.js",
  ".",
  "?a",
  "@",
  "a%b",
  "fs",
  "node:fs",
  "node:no-such-module",
  "https://example.com/a/../b.js",
  "other:thing",
  "data:text/javascript,1",
  "",
  undefined,
  5,
  Symbol("name"),
]) {
  resolve(specifier)
}
const { name, length } = import.meta.resolve
console.log(`import.meta.resolve is named ${name}, takes ${length} arguments and has ${Object.getOwnPropertyNames(import.meta.resolve)}`)
console.log(`import.meta has ${Object.keys(import.meta)}`)
