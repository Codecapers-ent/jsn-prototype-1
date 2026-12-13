// Every form of export declaration. Each name is exported once.
export var a = 1
export let b = 2, c
export const d = 3
export function e() {}
export async function f() {}
export function* g() {}
export async function* h() {}
export class I {}
const local1 = 1, local2 = 2, local3 = 3, local4 = 4, local5 = 5, local6 = 6
export { a as aa }
export { local1, local2 as renamed2, }
export {}
export { local3 as "string name" }
export { local4 as default }
export { local5 as if, local6 as class }
export * from "./a.js"
export * as namespace from "./b.js"
export * as "string namespace" from "./c.js"
export { x } from "./d.js"
export { y as z, default as fromDefault } from "./e.js"
export { "string" as "other string" } from "./g.js"
export { "string" } from "./h.js"
export {} from "./i.js"
const [j, k] = [1, 2]
export { j, k as l }
export const { m, n: o } = object, [p] = array
