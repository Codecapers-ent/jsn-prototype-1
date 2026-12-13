//
// Exports a named class declaration as the default export.
//

//
// A point on a plane.
//
export default class Point {
  //
  // Stores the coordinates.
  //
  constructor(x, y) {
    this.x = x
    this.y = y
  }

  //
  // Returns the point as text.
  //
  toString() {
    return `(${this.x}, ${this.y})`
  }
}
