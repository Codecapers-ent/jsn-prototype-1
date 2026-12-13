//
// Object.assign copies own enumerable properties, string and symbol keys alike, from each source
// in turn through [[Get]] and [[Set]], so getters run on the source and setters on the target.
//

const tag = Symbol("tag")
const target = { a: 1 }
const result = Object.assign(target, { b: 2 }, null, undefined, { a: 3, [tag]: "symbol" })
console.log(result === target)
console.log(target.a, target.b, target[tag])

const source = {
  get computed() {
    console.log("getter runs")
    return 10
  },
}
const withSetter = {
  set computed(value) {
    console.log("setter receives " + value)
  },
}
Object.assign(withSetter, source)

console.log(JSON.stringify(Object.assign({}, "ab", [9])))

const frozen = Object.freeze({ x: 1 })
try {
  Object.assign(frozen, { x: 2 })
} catch (error) {
  console.log(error.constructor.name)
}
