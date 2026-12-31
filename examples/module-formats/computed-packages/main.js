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

for (const specifier of [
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
]) {
  await report(specifier)
}
