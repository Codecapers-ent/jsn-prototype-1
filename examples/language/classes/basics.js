// Defines a class with a constructor, methods, fields, getters, setters and static members.
class Point {
  x = 0
  y = 0
  static origin = new Point()
  static count = 0

  constructor(x, y) {
    if (x !== undefined) {
      this.x = x
      this.y = y
    }
    Point.count++
  }

  get length() {
    return Math.hypot(this.x, this.y)
  }

  set coordinates([x, y]) {
    this.x = x
    this.y = y
  }

  add(other) {
    return new Point(this.x + other.x, this.y + other.y)
  }

  toString() {
    return `(${this.x}, ${this.y})`
  }

  static fromArray([x, y]) {
    return new Point(x, y)
  }
}

const first = new Point(3, 4)
const second = Point.fromArray([1, 2])
console.log(String(first), first.length)
console.log(`${first.add(second)}`)
first.coordinates = [6, 8]
console.log(`${first}`, first.length)
console.log("origin:", `${Point.origin}`, "points made:", Point.count)
console.log(typeof Point, Object.getOwnPropertyNames(Point.prototype).join(","))
console.log("methods are not enumerable:", Object.keys(first).join(","))

try {
  Point(1, 2)
} catch (error) {
  console.log("calling a class without new throws", error.name)
}

class Empty {}
console.log(new Empty() instanceof Empty, Empty.name, Empty.length, Point.length)
