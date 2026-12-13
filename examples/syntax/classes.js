// Class declarations and expressions: constructors, methods, getters, setters, static and
// computed members, `extends` and `super`.
class Empty {}
class Point {
  constructor(x, y) {
    this.x = x
    this.y = y
  }
  length() {
    return Math.sqrt(this.x * this.x + this.y * this.y)
  }
  get sum() { return this.x + this.y }
  set sum(value) { this.x = value - this.y }
  static origin() { return new Point(0, 0) }
  static get zero() { return 0 }
  static set zero(value) {}
  [Symbol.iterator]() {}
  ["computed" + "Name"]() {}
  static [key]() {}
  "string name"() {}
  42() {}
  *generator() { yield 1 }
  async asyncMethod() { await 1 }
  async *asyncGenerator() { yield await 1 }
  static async *staticAsyncGenerator() {}
  ;
}
class Child extends Point {
  constructor(...args) {
    super(...args)
    super.length()
    super["length"]()
  }
  length() { return super.length() * 2 }
  static origin() { return super.origin() }
}
const Anonymous = class {}
const Named = class Inner extends Base {}
class FromCall extends mixin(A, B) {}
class FromMember extends a.b.C {}
class FromParens extends (condition ? A : B) {}
class KeywordNames {
  get() {}
  set() {}
  static() {}
  async() {}
  static static() {}
  get get() {}
  set set(v) {}
  if() {}
  class() {}
  constructor() {}
}
class EmptyMembers { ;;; }
x = class { static {} }
export class Exported {}
export default class {}
