//
// Imports modules from data: URLs, which hold the module's text: with percent escapes and in base64,
// JavaScript and JSON, by static imports and by import(). Such a module can import built-in modules
// and other data: URLs. A relative path or a package name has no folder to start from there, so node
// refuses it.
//

import greeting, { shout } from "data:text/javascript,export%20default%20'hello';export const shout = (text) => text.toUpperCase()"
import * as encoded from "data:text/javascript;base64,ZXhwb3J0IGNvbnN0IHggPSA0Mg=="
import settings from "data:application/json,{\"name\":\"jsn\",\"list\":[1,2]}" with { type: "json" }
import nested from "data:text/javascript,import fs from 'node:fs';import one from 'data:text/javascript,export default 1';export default [typeof fs.readFileSync, one]"

console.log("data-urls.js starts")
console.log(shout(greeting), encoded.x, settings.name, settings.list.length, nested.join(" "))

const about = await import("data:text/javascript,export default [import.meta.url, typeof import.meta.filename, typeof import.meta.dirname, typeof this]")
console.log(about.default.join(" | "))

const first = await import("data:text/javascript,export default {}")
const again = await import("data:text/javascript,export " + "default {}")
console.log(`one module for one URL: ${first.default === again.default}`)

for (const load of [
  () => import("data:text/javascript,import './beside.js'"),
  () => import("data:text/javascript,import 'some-package'"),
  () => import("data:text/plain,hello"),
  () => import("data:text/javascript;base64,*"),
  () => import("data:application/json,1"),
]) {
  try {
    await load()
    console.log("never printed")
  } catch (error) {
    console.log(`${error.name} ${error.code}: ${error.message}`)
  }
}

for (const load of [
  () => import("data:text/javascript,this is not a program"),
  () => import("data:application/json,{", { with: { type: "json" } }),
]) {
  await load().catch((error) => console.log(`a data: URL with broken text: ${error.name} ${error.code}`))
}
