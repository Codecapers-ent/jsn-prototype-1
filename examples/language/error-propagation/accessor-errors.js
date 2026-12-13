// Shows that an error thrown by a getter propagates out of property access, spread, destructuring,
// Object.assign and JSON.stringify, and that getters run in property order up to the one that
// throws.
function makeSource(log) {
  return {
    get first() {
      log.push("first")
      return 1
    },
    get broken() {
      log.push("broken")
      throw new TypeError("broken getter")
    },
    get last() {
      log.push("last")
      return 3
    },
  }
}

function attempt(label, action) {
  const log = []
  const source = makeSource(log)
  try {
    const result = action(source)
    console.log(`${label}: no error, got`, result)
  } catch (error) {
    console.log(`${label}: ${error.name} "${error.message}", getters ran: ${log.join(", ")}`)
  }
}

attempt("property access", source => source.first + source.broken + source.last)
attempt("bracket access", source => source["broken"])
attempt("object spread", source => ({ ...source }))
attempt("destructuring", source => {
  const { first, broken, last } = source
  return first + broken + last
})
attempt("destructuring with rest", source => {
  const { last, ...rest } = source
  return rest
})
attempt("Object.assign", source => Object.assign({}, source))
attempt("JSON.stringify", source => JSON.stringify(source))
attempt("Object.values", source => Object.values(source))
attempt("for-in reading values", source => {
  const values = []
  for (const key in source) {
    values.push(source[key])
  }
  return values
})

const target = { partial: true }
try {
  Object.assign(target, makeSource([]))
} catch (error) {
  console.log("Object.assign copied before the throw:", JSON.stringify(target))
}

const order = []
const arrayLike = {
  get length() {
    order.push("length")
    return 2
  },
  get 0() {
    order.push("0")
    return "a"
  },
  get 1() {
    order.push("1")
    throw new RangeError("index 1")
  },
}
try {
  Array.from(arrayLike)
} catch (error) {
  console.log(`Array.from: ${error.name} "${error.message}", read: ${order.join(", ")}`)
}

const withToJSON = {
  ok: 1,
  nested: {
    toJSON() {
      throw new SyntaxError("toJSON failed")
    },
  },
}
try {
  JSON.stringify(withToJSON)
} catch (error) {
  console.log("toJSON:", error.name, error.message)
}

class Account {
  #balance = 0
  get balance() {
    if (this.#balance === 0) {
      throw new Error("empty account")
    }
    return this.#balance
  }
}
try {
  const { balance } = new Account()
  console.log("not reached", balance)
} catch (error) {
  console.log("class getter through destructuring:", error.message)
}
console.log("done")
