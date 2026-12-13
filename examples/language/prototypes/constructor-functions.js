// Writes constructor functions with methods on their prototype, the way code before classes did.
function Person(name, born) {
  this.name = name
  this.born = born
}
Person.prototype.age = function (year) {
  return year - this.born
}
Person.prototype.toString = function () {
  return `Person(${this.name})`
}

function Employee(name, born, title) {
  Person.call(this, name, born)
  this.title = title
}
Employee.prototype = Object.create(Person.prototype)
Employee.prototype.constructor = Employee
Employee.prototype.toString = function () {
  return `${Person.prototype.toString.call(this)} the ${this.title}`
}

const ada = new Person("Ada", 1815)
const grace = new Employee("Grace", 1906, "admiral")
console.log(ada.age(1852), String(ada))
console.log(grace.age(1992), `${grace}`)
console.log(grace instanceof Employee, grace instanceof Person, grace.constructor.name)
console.log(Object.getPrototypeOf(Employee.prototype) === Person.prototype)
console.log("shared method:", ada.age === grace.age)

function Counter() {
  if (!(this instanceof Counter)) {
    return new Counter()
  }
  this.count = 0
}
Counter.prototype.increment = function () {
  this.count++
  return this
}
console.log("works without new:", Counter().increment().increment().count)

function ReturnsObject() {
  this.ignored = true
  return { replaced: true }
}
console.log(new ReturnsObject())
function ReturnsPrimitive() {
  this.kept = true
  return 42
}
console.log(new ReturnsPrimitive())

console.log(typeof Person.prototype, Person.prototype.constructor === Person)
console.log(Object.getPrototypeOf(Person) === Function.prototype)
