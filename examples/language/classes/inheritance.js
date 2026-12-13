// Builds a class hierarchy with extends and super calls in constructors, methods and statics.
class Shape {
  static created = 0
  constructor(name) {
    this.name = name
    Shape.created++
  }
  area() {
    return 0
  }
  describe() {
    return `${this.name} with area ${this.area().toFixed(2)}`
  }
  static compare(first, second) {
    return first.area() - second.area()
  }
}

class Rectangle extends Shape {
  constructor(width, height) {
    super("rectangle")
    this.width = width
    this.height = height
  }
  area() {
    return this.width * this.height
  }
}

class Square extends Rectangle {
  constructor(side) {
    super(side, side)
    this.name = "square"
  }
  describe() {
    return super.describe() + ` (side ${this.width})`
  }
}

class Circle extends Shape {
  constructor(radius) {
    super("circle")
    this.radius = radius
  }
  area() {
    return Math.PI * this.radius ** 2
  }
  static compare(first, second) {
    return -super.compare(first, second)
  }
}

const shapes = [new Rectangle(3, 4), new Square(2), new Circle(1)]
for (const shape of shapes) {
  console.log(shape.describe())
}
shapes.sort(Shape.compare)
console.log("ascending:", shapes.map(shape => shape.name).join(" "))
shapes.sort(Circle.compare)
console.log("descending:", shapes.map(shape => shape.name).join(" "))
console.log("shapes created:", Shape.created)

const square = shapes.find(shape => shape instanceof Square)
console.log(square instanceof Square, square instanceof Rectangle, square instanceof Shape, square instanceof Circle)
console.log(Object.getPrototypeOf(Square) === Rectangle, Object.getPrototypeOf(Square.prototype) === Rectangle.prototype)
console.log("inherited static:", Square.created, Object.hasOwn(Square, "created"))

class Broken extends Shape {
  constructor() {
    try {
      this.name = "too early"
    } catch (error) {
      console.log("this before super throws", error.name)
    }
    super("broken")
  }
}
console.log(new Broken().name)

class Default extends Shape {}
console.log("the default constructor passes arguments on:", new Default("implicit").name)
