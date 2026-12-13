// Object literals: plain, shorthand and computed properties, methods, getters, setters, spread
// and every kind of key.
x = {}
x = { a: 1 }
x = { a: 1, b: 2, }
x = { a }
x = { a, b, c }
x = { "string key": 1, 'single': 2, 42: 3, 1.5: 4, 0x10: 5, 1n: 6 }
x = { [key]: 1, [a + b]: 2, ["literal"]: 3 }
x = { method() {}, "string method"() {}, 7() {}, [computed]() {} }
x = { get value() { return 1 }, set value(v) {} }
x = { get "string"() {}, set 8(v) {}, get [computed]() {}, set [computed](v) {} }
x = { get: 1, set: 2, async: 3, static: 4 }
x = { get, set, async, of }
x = { get() {}, set() {}, async() {}, static() {} }
x = { async method() {}, *generator() {}, async *asyncGenerator() {} }
x = { if: 1, class: 2, function: 3, new: 4, typeof: 5, null: 6, true: 7, default: 8 }
x = { __proto__: null }
x = { "__proto__": proto, __proto__() {} }
x = { ...spread, after: 1 }
x = { a: { b: { c: {} } } }
x = { f: function () {}, g: () => {}, h: class {} }
x = { set setter({ a, b }) {} }
