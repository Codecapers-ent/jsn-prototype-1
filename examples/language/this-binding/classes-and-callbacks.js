// Shows this inside class methods, getters, static methods and callbacks passed to other code.
class Counter {
  static instances = 0
  count = 0
  constructor(name) {
    this.name = name
    Counter.instances++
  }
  static describe() {
    return `${this.name} class with ${this.instances} instances`
  }
  get label() {
    return `${this.name}=${this.count}`
  }
  add(amount) {
    this.count += amount
    return this
  }
  addAll(amounts) {
    amounts.forEach(function (amount) {
      this.add(amount)
    }, this)
    return this
  }
  addAllWithArrow(amounts) {
    amounts.forEach(amount => this.add(amount))
    return this
  }
}

const clicks = new Counter("clicks").add(1).addAll([2, 3]).addAllWithArrow([4])
console.log(clicks.label)
console.log(Counter.describe())

const describe = Counter.describe
try {
  describe()
} catch (failure) {
  console.log("a static method called alone has no this:", failure.name)
}

class Sub extends Counter {
  static describe() {
    return "sub: " + super.describe()
  }
}
new Sub("sub")
console.log(Sub.describe())

const getterOwner = { name: "getter owner", get self() { return this.name } }
const inheritor = Object.create(getterOwner)
inheritor.name = "inheritor"
console.log("a getter sees the object it was read through:", inheritor.self)

function runCallback(callback) {
  return callback()
}
const widget = {
  name: "widget",
  regular() {
    return runCallback(function () {
      return this === undefined ? "lost this" : this.name
    })
  },
  arrow() {
    return runCallback(() => this.name)
  },
  bound() {
    return runCallback(function () {
      return this.name
    }.bind(this))
  },
}
console.log(widget.regular(), widget.arrow(), widget.bound())
