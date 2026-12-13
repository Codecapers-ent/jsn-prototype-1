//
// Defines classes without a name: assigned to a variable, passed as an argument, returned from a
// function as a mixin, constructed the moment they are defined, and stored in an object. A class
// expression takes the name of the variable or property it is assigned to, and has an empty name
// otherwise.
//

const Point = class {
  //
  // Stores the coordinates.
  //
  constructor(x, y) {
    this.x = x
    this.y = y
  }

  //
  // Returns the distance from the origin.
  //
  length() {
    return Math.hypot(this.x, this.y)
  }
}
console.log("assigned to a variable:", Point.name, new Point(3, 4).length())

const Named = class Inner {
  //
  // Returns the name the class has inside its own body.
  //
  static innerName() {
    return Inner.name
  }
}
console.log("a named class expression keeps its own name:", Named.name, Named.innerName())
console.log("its name is only visible inside it:", typeof Inner)

//
// Returns the name of the class passed in, and makes an instance of it.
//
function describe(Class) {
  return `name "${Class.name}", instance of it: ${new Class() instanceof Class}`
}
console.log("passed as an argument:", describe(class {}))

const Serializable = (Base) => class extends Base {
  //
  // Returns the fields of the instance as JSON.
  //
  serialize() {
    return JSON.stringify(this)
  }
}

const Comparable = (Base) => class extends Base {
  //
  // Returns whether the other instance has the same length.
  //
  sameLength(other) {
    return this.length() === other.length()
  }
}

const RichPoint = Comparable(Serializable(Point))
const rich = new RichPoint(6, 8)
console.log("mixins:", rich.serialize(), rich.sameLength(new RichPoint(8, 6)), rich.length())
const mixinName = Object.getPrototypeOf(RichPoint).name
console.log("mixin classes have empty names:", JSON.stringify(mixinName))

const singleton = new (class {
  //
  // Sets the starting count.
  //
  constructor() {
    this.count = 100
  }

  //
  // Adds one and returns the count.
  //
  next() {
    this.count += 1
    return this.count
  }
})()
console.log("constructed at once:", singleton.next(), singleton.next())
console.log("its class has an empty name:", JSON.stringify(singleton.constructor.name))

const figures = {
  Square: class {
    //
    // Stores the side.
    //
    constructor(side) {
      this.side = side
    }

    //
    // Returns the area.
    //
    area() {
      return this.side ** 2
    }
  },
  Circle: class {
    //
    // Stores the radius.
    //
    constructor(radius) {
      this.radius = radius
    }

    //
    // Returns the area, rounded to two decimals.
    //
    area() {
      return Math.round(Math.PI * this.radius ** 2 * 100) / 100
    }
  },
}
for (const [key, Figure] of Object.entries(figures)) {
  console.log(`stored under ${key}: name ${Figure.name}, area ${new Figure(2).area()}`)
}

const withStatic = class {
  static created = 0
  static {
    this.created = 1
  }
  #secret = "hidden"
  reveal = () => this.#secret
}
console.log("static block and fields:", withStatic.created, new withStatic().reveal())
console.log("typeof a class expression:", typeof withStatic)
