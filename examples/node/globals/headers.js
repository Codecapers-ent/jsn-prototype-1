// Headers: the constructor's three forms, append, set, delete, get, has and getSetCookie,
// the sorted and combined iteration with one pair for each Set-Cookie value, forEach,
// util.inspect's view, and the TypeErrors undici gives for each wrong argument.

const h = new Headers({ "Content-Type": "text/plain", "X-B": " two " })
h.append("x-a", "1"); h.append("X-A", "2"); h.append("set-cookie", "a=1"); h.append("Set-Cookie", "b=2")
console.log(h.get("x-a"), h.has("X-B"), h.get("nope"), h.getSetCookie())
console.log([...h], [...h.keys()], [...h.values()])
h.forEach((v, k, o) => console.log(k, v, o === h))
console.log(h)
console.log(Object.prototype.toString.call(h), Object.prototype.toString.call(h.entries()), Object.getPrototypeOf(Object.getPrototypeOf(h.entries())) === Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]())))
const h2 = new Headers(h); console.log([...h2])
console.log([...new Headers([["a", "b"], ["c", "d"]])])
for (const bad of [() => new Headers([["a"]]), () => new Headers(5), () => h.append("bad name", "x"), () => h.get(), () => Headers.prototype.get.call({}, "a"), () => h.set("a", "\u0100"), () => h.append("a", "x\ny"), () => Headers(), () => h.entries().next.call({}), () => h.forEach(5)]) {
  try { bad(); console.log("no throw") } catch (e) { console.log(e.name, e.message, e.code) }
}
h.delete("x-a"); console.log(h.has("x-a"))
console.log(Object.keys(Headers.prototype), Headers.prototype[Symbol.iterator] === Headers.prototype.entries, Headers.name, Headers.length)
console.log(new Headers({ "__proto__": "x", a: "b" }))
