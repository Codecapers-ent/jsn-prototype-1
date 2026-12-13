//
// A Proxy whose handler implements all 13 traps and logs each call before passing it on to Reflect,
// so the output shows which trap each operation reaches and with which arguments.
//

const log = []
const describe = (value) =>
  typeof value === "symbol"
    ? value.toString()
    : typeof value === "function"
      ? "function"
      : JSON.stringify(value)
const handler = {}
for (const trap of [
  "get",
  "set",
  "has",
  "deleteProperty",
  "ownKeys",
  "getOwnPropertyDescriptor",
  "defineProperty",
  "getPrototypeOf",
  "setPrototypeOf",
  "isExtensible",
  "preventExtensions",
  "apply",
  "construct",
]) {
  handler[trap] = (target, ...rest) => {
    const shown =
      trap === "get" || trap === "set"
        ? rest.slice(0, -1)
        : trap === "apply" || trap === "construct"
          ? [rest[1]]
          : rest
    console.log(trap + "(" + shown.map(describe).join(", ") + ")")
    return Reflect[trap](target, ...rest)
  }
}

function Target(value) {
  if (!new.target) {
    return { value }
  }
  this.value = value
}
Target.prop = 1
const proxy = new Proxy(Target, handler)

console.log("-> " + proxy.prop)
proxy.prop = 2
console.log("-> " + ("prop" in proxy))
console.log("-> " + delete proxy.prop)
console.log("-> " + Object.keys(proxy).join(","))
console.log("-> " + typeof Object.getOwnPropertyDescriptor(proxy, "name"))
Object.defineProperty(proxy, "added", { value: 3, configurable: true })
console.log("-> " + (Object.getPrototypeOf(proxy) === Function.prototype))
Object.setPrototypeOf(proxy, Function.prototype)
console.log("-> " + Object.isExtensible(proxy))
console.log("-> " + proxy(5).value)
console.log("-> " + new proxy(6).value)
Object.preventExtensions(proxy)
console.log("-> " + Object.isExtensible(proxy))
