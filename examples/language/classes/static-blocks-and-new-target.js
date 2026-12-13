// Initializes classes in static blocks and uses new.target to spot abstract classes and subclasses.
class Config {
  static values = {}
  static {
    const pairs = [["host", "localhost"], ["port", 8080]]
    for (const [key, value] of pairs) {
      Config.values[key] = value
    }
    this.ready = true
  }
  static {
    this.summary = `${this.values.host}:${this.values.port}`
  }
}
console.log(Config.summary, Config.ready)

class Animal {
  constructor() {
    if (new.target === Animal) {
      throw new TypeError("Animal is abstract")
    }
    this.kind = new.target.name
  }
}
class Cat extends Animal {}
class Lion extends Cat {}
console.log(new Cat().kind, new Lion().kind)
try {
  new Animal()
} catch (error) {
  console.log(error.message)
}

function whoCalled() {
  return new.target === undefined ? "called as a function" : `constructed as ${new.target.name}`
}
console.log(whoCalled(), "|", new whoCalled() instanceof whoCalled)

const instances = []
class Tracked {
  static #registry = []
  static {
    instances.push("static block saw the private registry: " + Array.isArray(Tracked.#registry))
  }
}
console.log(instances[0])

const order = []
class Order {
  static first = order.push("static field 1")
  static {
    order.push("static block")
  }
  static second = order.push("static field 2")
}
console.log(order.join(" > "))
