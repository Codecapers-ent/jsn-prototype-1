// Builds objects with shorthand, computed keys, methods, numeric keys and spread.
const name = "Widget"
const price = 9.99
const field = "color"
let counter = 0

const product = {
  name,
  price,
  [field]: "blue",
  [`${field}Code`]: "#00f",
  ["id" + ++counter]: true,
  "quoted key": 1,
  42: "number key",
  describe() {
    return `${this.name} costs ${this.price}`
  },
}
console.log(product.describe())
console.log(product.color, product.colorCode, product.id1, product["quoted key"], product[42], product["42"])
console.log(Object.keys(product).join(" | "))

const ordering = { b: 1, 2: "two", a: 2, 1: "one", [Symbol("s")]: 3, "-1": "minus" }
console.log("integer keys come first:", Object.keys(ordering).join(" "))

const defaults = { theme: "light", size: 12, debug: false }
const overrides = { size: 16, debug: true }
const merged = { ...defaults, ...overrides, extra: "yes" }
console.log(merged)
console.log("spread of null and strings:", { ...null, ...undefined, ..."hi" })

const nested = { level: 1, child: { level: 2, child: { level: 3 } } }
console.log(nested.child.child.level)
const copy = { ...nested }
copy.child.level = 20
console.log("spread copies one level:", nested.child.level)

delete product.price
console.log("after delete:", "price" in product, product.price)
console.log("hasOwn:", Object.hasOwn(product, "name"), Object.hasOwn(product, "toString"))
console.log("duplicate keys keep the last:", { key: 1, key: 2 }.key)
