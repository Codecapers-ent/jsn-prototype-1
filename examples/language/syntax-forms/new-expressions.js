// Shows which function each form of `new` calls and with which arguments: `new` with and without an argument list, on a member chain, followed by a member access, and with a parenthesised callee.
const calls = []

class Foo {
  constructor(...args) {
    calls.push(`Foo(${args.length})`)
    this.argumentCount = arguments.length
    this.bar = "Foo instance property"
  }
}

Foo.bar = function bar() {
  calls.push(`Foo.bar(${arguments.length})`)
  this.made = "by Foo.bar"
}

const a = { b: { C: class C { constructor() { calls.push(`a.b.C(${arguments.length})`) } } } }

function getClass() {
  calls.push("getClass()")
  return Foo
}

function report(form, value) {
  console.log(form.padEnd(22), value.constructor.name.padEnd(4), JSON.stringify(calls))
  calls.length = 0
}

report("new Foo", new Foo)
report("new Foo()", new Foo())
report("new Foo(1, 2)", new Foo(1, 2))
report("new a.b.C", new a.b.C)
report("new Foo.bar()", new Foo.bar())

// `new Foo().bar` constructs Foo with an empty argument list and then reads bar from the result.
const fooBar = new Foo().bar
console.log("new Foo().bar".padEnd(22), JSON.stringify(fooBar), JSON.stringify(calls))
calls.length = 0

// `new (getClass())()` calls getClass first and then constructs what it returns.
report("new (getClass())()", new (getClass())())

// A constructor called without an argument list sees arguments.length 0, the same as with `()`.
console.log("arguments.length:", new Foo().argumentCount, (new Foo).argumentCount, new Foo(7).argumentCount)
calls.length = 0

// `new Foo.bar` reads Foo.bar first and constructs it, so the result is a Foo.bar object.
const madeByBar = new Foo.bar
console.log("new Foo.bar made:", madeByBar.made, madeByBar instanceof Foo.bar, madeByBar instanceof Foo)
calls.length = 0

// `new` binds tighter than a call, so `new getClass` constructs getClass itself. getClass returns an object (the Foo class), so `new` returns that object.
const fromGetClass = new getClass
console.log("new getClass:", fromGetClass === Foo, JSON.stringify(calls))
