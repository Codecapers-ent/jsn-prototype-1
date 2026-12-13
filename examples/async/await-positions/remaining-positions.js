//
// Uses `await` in positions the other async examples leave out: a switch discriminant and its
// case tests, `throw await`, `new (await C)()`, `class extends (await base())`, an awaited tag of
// a tagged template, `delete (await obj).x` and a class's computed key inside an async function.
// Each line prints the value and the order in which the awaits ran.
//

const order = []

//
// Returns a promise for the value, after noting the label in the order list.
//
function later(label, value) {
  order.push(label)
  return Promise.resolve(value)
}

//
// Prints a line with the order of the awaits so far, then clears the order list.
//
function report(text) {
  console.log(`${text} (order: ${order.join(", ")})`)
  order.length = 0
}

async function main() {
  switch (await later("discriminant", 2)) {
    case await later("case 1", 1):
      report("matched case 1")
      break
    case await later("case 2", 2):
      report("matched case 2")
      break
    case await later("case 3", 3):
      report("matched case 3")
      break
  }

  try {
    throw await later("throw operand", "thrown value")
  } catch (error) {
    report(`caught ${error}`)
  }

  class Point {
    constructor() {
      this.kind = "point"
    }
  }
  const point = new (await later("constructor", Point))()
  report(`new (await C)() made a ${point.kind}`)

  //
  // Returns a promise for a base class, so `extends` has to await it.
  //
  function base() {
    return later("base class", class Base {
      greet() {
        return "hello from Base"
      }
    })
  }
  class Derived extends (await base()) {}
  report(`class extends (await base()): ${new Derived().greet()}`)

  const tag = (strings, ...values) => `${strings.join("|")} with ${values.join(",")}`
  report(`awaited tag: ${(await later("tag", tag))`a${1}b${2}c`}`)

  const target = { x: 1, y: 2 }
  const deleted = delete (await later("delete target", target)).x
  report(`delete (await obj).x is ${deleted}, keys left: ${Object.keys(target)}`)

  class Keyed {
    [await later("computed key", "named")]() {
      return "method with an awaited name"
    }
  }
  report(`computed key: ${new Keyed().named()}`)
}

await main()
