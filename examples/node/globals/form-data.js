// FormData: append, set, delete, get, getAll and has, Blob values made Files with their
// names, the iteration and forEach, util.inspect's view, and the errors undici gives.

import util from "node:util"

const fd = new FormData()
fd.append("a", "1"); fd.append("b", new Blob(["xy"], { type: "text/plain" })); fd.append("a", "2"); fd.append("c", new Blob(["z"]), "name.txt")
console.log(fd.get("a"), fd.getAll("a"), fd.has("b"), fd.has("q"), fd.get("q"))
const b = fd.get("b"); console.log(b instanceof File, b.name, b.type, b.size)
const c = fd.get("c"); console.log(c.name, c.type, c.size)
console.log([...fd.keys()], [...fd.values()].map(v => typeof v === "string" ? v : v.name), fd.entries().next())
fd.forEach((v, k, o) => console.log(k, typeof v, o === fd))
fd.set("a", "3"); console.log([...fd.keys()], fd.getAll("a"))
fd.set("z", "new"); fd.delete("b"); console.log([...fd.keys()])
console.log(Object.prototype.toString.call(fd), Object.prototype.toString.call(fd.keys()), Object.keys(FormData.prototype))
const plain = new FormData(); plain.append("x", "1"); plain.append("x", "2"); plain.append("y", "3")
console.log(util.inspect(plain, { colors: false }))
for (const bad of [() => new FormData(1), () => fd.append("a"), () => fd.append("a", "b", "c"), () => FormData.prototype.get.call({}, "a"), () => fd.keys().next.call(new Headers().keys()), () => FormData()]) {
  try { bad(); console.log("no throw") } catch (e) { console.log(e.name, e.message, e.code) }
}
fd.append("u", "\ud800"); console.log(fd.get("u").charCodeAt(0).toString(16))
