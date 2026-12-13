// Spreads objects to copy, merge and update them without changing the original.
const state = { user: "kim", count: 1, items: ["pen"] }
const next = { ...state, count: state.count + 1 }
console.log(state.count, next.count, next.user)

const updated = { ...state, items: [...state.items, "ink"] }
console.log(state.items, updated.items)

function withDefaults(options) {
  return { retries: 3, timeout: 1000, verbose: false, ...options }
}
console.log(withDefaults({ timeout: 50 }))
console.log(withDefaults())

const getterSource = {
  get computed() {
    return "value from a getter"
  },
}
const plain = { ...getterSource }
console.log(Object.getOwnPropertyDescriptor(plain, "computed").value)

const hidden = Object.defineProperty({ shown: 1 }, "hidden", { value: 2, enumerable: false })
console.log("only enumerable own properties:", { ...hidden })

const tag = Symbol("tag")
const withSymbol = { [tag]: "symbol value", plain: true }
console.log("symbols are copied too:", { ...withSymbol }[tag])

const { count, ...others } = next
console.log(count, others)

const order = { b: 2, a: 1 }
console.log("later keys keep their first position:", { ...order, b: 20, c: 3 })
