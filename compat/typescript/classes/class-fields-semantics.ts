// Class fields use define semantics, with index signatures and static members
//
// Classes: with an ES2022 target, a field defines its property even over an accessor.

class Base {
  set value(newValue: number) {
    console.log("setter ran", newValue)
  }
}

class Derived extends Base {
  [key: string]: unknown
  value = 1
  static count: number = 0
  static {
    Derived.count++
  }
}

const derived = new Derived()
console.log(derived.value, Object.getOwnPropertyNames(derived).join(","), Derived.count)
