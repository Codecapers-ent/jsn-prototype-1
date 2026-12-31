//
// Imports by name what CommonJS modules export, in each form node finds without running the module,
// as its cjs-module-lexer does: assignments, definitions, an object literal, a forwarded require, the
// output of the TypeScript compiler, of Babel and of a bundler, and TypeScript.
//
import { one, two, three } from "./forwards.cjs"
import { first, second } from "./literal.cjs"
import { own, one as oneThroughTypeScript, __esModule } from "./typescript-output.cjs"
import { two as twoThroughBabel } from "./babel-output.cjs"
import { hinted } from "./bundler-output.cjs"
import { typed, counted, last } from "./typed.cts"
import * as forwards from "./forwards.cjs"
import * as literal from "./literal.cjs"
import * as typescriptOutput from "./typescript-output.cjs"
import * as babelOutput from "./babel-output.cjs"
import * as bundlerOutput from "./bundler-output.cjs"
import * as forwardsModule from "./forwards-module.cjs"

console.log(one, two, three)
console.log(first, second)
console.log(own, oneThroughTypeScript, __esModule)
console.log(twoThroughBabel, hinted)
console.log(typed, counted, last)
console.log(forwardsModule.default.fromModule)
for (const namespace of [forwards, literal, typescriptOutput, babelOutput, bundlerOutput, forwardsModule]) {
  console.log(Object.keys(namespace).join(" "))
}
