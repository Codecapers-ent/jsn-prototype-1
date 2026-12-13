//
// console.log with functions, classes and class instances: functions print with their kind and
// name, and an instance prints with its class name and its own fields.
//

class Point {
  constructor(x, y) {
    this.x = x
    this.y = y
  }
  length() {
    return Math.hypot(this.x, this.y)
  }
}
class Point3D extends Point {
  #secret = "private fields stay hidden"
  constructor(x, y, z) {
    super(x, y)
    this.z = z
  }
}
class Empty {}
class Tagged {
  get [Symbol.toStringTag]() {
    return "TagValue"
  }
}

console.log(new Point(1, 2), new Point3D(1, 2, 3), new Empty())
console.log(new Tagged())
console.log([new Point(0, 0)], { origin: new Point(0, 0) })
console.log(Point, Point3D, Empty, class {})
console.log(
  function named() {},
  () => {},
  async function asyncNamed() {},
  function* generatorNamed() {},
)
console.log(
  async () => {},
  async function* asyncGenerator() {},
  Math.max,
  Point.prototype.length,
)
console.log(function () {}.bind(null), Point.prototype.length.bind(null))

function withProperties() {}
withProperties.extra = "property"
console.log(withProperties)
console.log(Object.create(Point.prototype), Object.create(new Point(1, 1)))

function OldStyle(value) {
  this.value = value
}
console.log(new OldStyle(5))
const anonymousInstance = new (class {
  field = 1
})()
console.log(anonymousInstance)
