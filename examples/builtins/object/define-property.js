//
// Object.defineProperty and Object.defineProperties create data and accessor properties with
// explicit attributes; attributes left out default to false. Object.getOwnPropertyDescriptor and
// Object.getOwnPropertyDescriptors read them back.
//

const point = {}
Object.defineProperty(point, "x", { value: 3, enumerable: true })
Object.defineProperty(point, "y", {
  get() {
    return this.x * 2
  },
  enumerable: false,
  configurable: true,
})

console.log(point.x, point.y)
console.log(JSON.stringify(Object.getOwnPropertyDescriptor(point, "x")))
const yDescriptor = Object.getOwnPropertyDescriptor(point, "y")
console.log(
  typeof yDescriptor.get,
  yDescriptor.set,
  yDescriptor.enumerable,
  yDescriptor.configurable,
)
console.log(Object.getOwnPropertyDescriptor(point, "missing"))

try {
  point.x = 4
} catch (error) {
  console.log("write: " + error.constructor.name)
}
try {
  Object.defineProperty(point, "x", { value: 5 })
} catch (error) {
  console.log("redefine: " + error.constructor.name)
}
Object.defineProperty(point, "x", { value: 3 })
console.log("same value accepted")

Object.defineProperties(point, {
  z: { value: 9, writable: true, enumerable: true, configurable: true },
  label: { get: () => "point" },
})
console.log(Object.keys(point).join(","), point.z, point.label)

const descriptors = Object.getOwnPropertyDescriptors({
  a: 1,
  get b() {
    return 2
  },
})
console.log(Object.keys(descriptors).join(","))
console.log(
  descriptors.a.value,
  descriptors.a.writable,
  descriptors.a.enumerable,
  descriptors.a.configurable,
)
console.log(typeof descriptors.b.get, descriptors.b.set)

const copy = Object.defineProperties(
  {},
  Object.getOwnPropertyDescriptors({
    get now() {
      return "getter kept"
    },
  }),
)
console.log(copy.now)

try {
  Object.defineProperty({}, "bad", { value: 1, get() {} })
} catch (error) {
  console.log("mixed: " + error.constructor.name)
}

const list = [1, 2, 3]
Object.defineProperty(list, "length", { value: 1 })
console.log(list.length, list[1])
