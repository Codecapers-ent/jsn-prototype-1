//
// Exports an anonymous class as the default export.
//
export default class {
  //
  // Stores the side of the square.
  //
  constructor(side) {
    this.side = side
  }

  //
  // Returns the area of the square.
  //
  area() {
    return this.side * this.side
  }
}
