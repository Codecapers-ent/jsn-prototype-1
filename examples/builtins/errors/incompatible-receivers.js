//
// The TypeError a built-in method throws when it is called on the wrong kind of value. V8 names
// the value the side-effect-free way: a string without quotes, an object as #<Object>, an
// array as [object Array] and a typed array as [object Int8Array].
//

const receivers = [[], {}, "text", 7n, null, new Int8Array(1), new Date(0), new Error("boom"), Symbol("s")]
const methods = {
  "Map.prototype.get": (r) => Map.prototype.get.call(r),
  "WeakRef.prototype.deref": (r) => WeakRef.prototype.deref.call(r),
  "Promise.prototype.then": (r) => Promise.prototype.then.call(r),
  "RegExp.prototype.exec": (r) => RegExp.prototype.exec.call(r, ""),
  "RegExp.prototype.toString": (r) => RegExp.prototype.toString.call(r),
  "RegExp.prototype.global": (r) => Object.getOwnPropertyDescriptor(RegExp.prototype, "global").get.call(r),
  "Generator.prototype.next": (r) => Object.getPrototypeOf(function* () {}()).next.call(r),
  "Uint8Array.prototype.toHex": (r) => Uint8Array.prototype.toHex.call(r),
}
for (const [name, method] of Object.entries(methods)) {
  for (const receiver of receivers) {
    try {
      method(receiver)
      console.log(name, "accepted", typeof receiver)
    } catch (error) {
      console.log(error.message)
    }
  }
}
console.log([..."a1b2".matchAll({ [Symbol.matchAll]: RegExp.prototype[Symbol.matchAll], flags: "g", source: "x" })].length)
