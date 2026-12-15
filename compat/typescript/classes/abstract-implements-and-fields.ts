// Abstract classes, implements clauses, declared fields and definite assignment
//
// Classes: `abstract`, `implements`, `declare` fields and `!` fields are erased.

interface Shape { area(): number }

abstract class Base implements Shape {
  abstract area(): number
  declare tag: string
  ready!: boolean
  print(): string {
    return this.constructor.name + "=" + this.area()
  }
}

class Square extends Base {
  constructor(private side: number) {
    super()
  }
  area(): number {
    return this.side ** 2
  }
}

const square = new Square(3)
console.log(square.print(), "tag" in square, "ready" in square, square.ready)
