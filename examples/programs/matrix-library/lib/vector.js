//
// A vector of numbers with methods for the arithmetic operators JavaScript has no overloading
// for: plus, minus, times, dot and cross. A vector converts to its length when used as a number
// and to (x, y, z) text when used as a string.
//

import { formatNumber } from "./format.js"

//
// An immutable vector of any dimension.
//
export class Vector {
  //
  // The components, frozen so a vector never changes after it is made.
  //
  components

  //
  // Creates the vector from its components.
  //
  constructor(...components) {
    this.components = Object.freeze(components)
  }

  //
  // The number of components.
  //
  get dimension() {
    return this.components.length
  }

  //
  // Throws a RangeError unless the other vector has the same dimension.
  //
  #checkDimension(other) {
    if (other.dimension !== this.dimension) {
      throw new RangeError(
        `cannot combine a vector of ${this.dimension} with one of ${other.dimension}`,
      )
    }
  }

  //
  // Returns the sum of this vector and the other.
  //
  plus(other) {
    this.#checkDimension(other)
    return new Vector(...this.components.map((value, index) => value + other.components[index]))
  }

  //
  // Returns this vector minus the other.
  //
  minus(other) {
    this.#checkDimension(other)
    return new Vector(...this.components.map((value, index) => value - other.components[index]))
  }

  //
  // Returns this vector scaled by the number.
  //
  times(scalar) {
    return new Vector(...this.components.map((value) => value * scalar))
  }

  //
  // Returns the dot product with the other vector.
  //
  dot(other) {
    this.#checkDimension(other)
    return this.components.reduce((sum, value, index) => sum + value * other.components[index], 0)
  }

  //
  // Returns the cross product with the other vector. Both must have three components.
  //
  cross(other) {
    if (this.dimension !== 3 || other.dimension !== 3) {
      throw new RangeError("the cross product needs two vectors of 3")
    }
    const [ax, ay, az] = this.components
    const [bx, by, bz] = other.components
    return new Vector(ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx)
  }

  //
  // The length of the vector.
  //
  get length() {
    return Math.sqrt(this.dot(this))
  }

  //
  // Returns whether the other vector has the same components.
  //
  equals(other) {
    if (this.dimension !== other.dimension) {
      return false
    }
    return this.components.every((value, index) => value === other.components[index])
  }

  //
  // Yields the components, so a vector spreads and destructures like an array.
  //
  *[Symbol.iterator]() {
    yield* this.components
  }

  //
  // Converts the vector to its length for a number and to its text otherwise.
  //
  [Symbol.toPrimitive](hint) {
    if (hint === "number") {
      return this.length
    }
    return `(${this.components.map((value) => formatNumber(value)).join(", ")})`
  }
}
