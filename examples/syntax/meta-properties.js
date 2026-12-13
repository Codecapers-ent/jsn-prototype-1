// `new.target`, `import.meta` and `super` in the places they can stand.
function F() {
  if (!new.target) throw new TypeError()
  const arrow = () => new.target
}
x = function () { return new.target }
x = { method() { return super.method() + super["computed"] } }
x = { get g() { return super.g }, set s(v) { super.s = v } }
class A extends B {
  constructor() {
    super()
    new.target
    const arrow = () => super.method()
    const call = () => super()
  }
  method() { return super.method() }
  static method() { return super.method() }
  field = super.field
  static field = new.target
  static { super.staticBlock; new.target }
}
x = import.meta
