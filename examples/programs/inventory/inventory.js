//
// Runs a small store's inventory whose product records are Proxies that validate every change:
// adds products, moves stock, tries changes the schema refuses, reads a record through the traps
// that hide internal fields, and closes the store with a revocable proxy.
//

import { Inventory } from "./lib/inventory.js"

//
// Runs the step and prints its result, or the error it threw.
//
function attempt(description, step) {
  try {
    console.log(`ok     ${description}: ${step()}`)
  } catch (error) {
    console.log(`failed ${description}: ${error.name}: ${error.message}`)
  }
}

const store = new Inventory()

attempt("add a kettle", () => {
  return store.addProduct({
    sku: "KTL-001",
    name: "Kettle",
    priceCents: 2499,
    quantity: 12,
    reorderLevel: 5,
  }).name
})
attempt("add a mug", () => {
  return store.addProduct({
    sku: "MUG-002",
    name: "Mug",
    priceCents: 650,
    quantity: 40,
    reorderLevel: 10,
    tags: ["kitchen"],
  }).name
})
attempt("add a teapot", () => {
  return store.addProduct({
    sku: "TPT-003",
    name: "Teapot",
    priceCents: 3200,
    quantity: 3,
  }).name
})
attempt("add a bad SKU", () => {
  return store.addProduct({
    sku: "kettle",
    name: "Kettle",
    priceCents: 1,
    quantity: 1,
  })
})
attempt("add without a price", () => {
  return store.addProduct({
    sku: "CUP-004",
    name: "Cup",
    quantity: 1,
  })
})
attempt("add an unknown field", () => {
  return store.addProduct({
    sku: "CUP-004",
    name: "Cup",
    priceCents: 1,
    quantity: 1,
    colour: "red",
  })
})
attempt("add the kettle twice", () => {
  return store.addProduct({
    sku: "KTL-001",
    name: "Kettle",
    priceCents: 2499,
    quantity: 1,
  })
})

attempt("receive 8 kettles", () => store.receive("KTL-001", 8))
attempt("ship 15 kettles", () => store.ship("KTL-001", 15))
attempt("ship 10 more kettles", () => store.ship("KTL-001", 10))
attempt("ship half a mug", () => store.ship("MUG-002", 0.5))
attempt("ship 35 mugs", () => store.ship("MUG-002", 35))
attempt("ship a missing product", () => store.ship("XYZ-999", 1))

const kettle = store.product("KTL-001")
attempt("set the price to a string", () => {
  kettle.priceCents = "free"
  return kettle.priceCents
})
attempt("set a negative price", () => {
  kettle.priceCents = -1
  return kettle.priceCents
})
attempt("rename the kettle", () => {
  kettle.name = "Electric kettle"
  return kettle.name
})
attempt("define a price", () => {
  Object.defineProperty(kettle, "priceCents", {
    value: 1.5,
  })
  return kettle.priceCents
})
attempt("delete the name", () => {
  delete kettle.name
  return kettle.name
})
attempt("delete the reorder level", () => {
  delete kettle.reorderLevel
  return `reorderLevel in kettle is ${"reorderLevel" in kettle}`
})
attempt("restore the reorder level", () => {
  kettle.reorderLevel = 5
  return kettle.reorderLevel
})

console.log("")
console.log(`the hidden field reads as ${kettle._addedOrder}`)
console.log(`"_addedOrder" in kettle is ${"_addedOrder" in kettle}`)
console.log(`keys: ${Object.keys(kettle).join(", ")}`)
console.log(`JSON: ${JSON.stringify(kettle)}`)
console.log(`low stock: ${store.lowStock().join(", ")}`)
console.log(`stock value: ${(store.stockValueCents() / 100).toFixed(2)}`)
for (const product of store) {
  const price = (product.priceCents / 100).toFixed(2).padStart(6)
  const quantity = String(product.quantity).padStart(3)
  console.log(`  ${product.sku}  ${product.name.padEnd(16)} ${quantity} x ${price}`)
}

console.log("")
console.log("audit log:")
for (const line of store.auditLog) {
  console.log(`  ${line}`)
}

console.log("")
const { proxy: counter, revoke } = Proxy.revocable(
  {
    visits: 0,
  },
  {},
)
counter.visits += 1
console.log(`a revocable proxy works until it is revoked: ${counter.visits}`)
revoke()
try {
  counter.visits += 1
} catch (error) {
  console.log(`after revoke, any use throws a ${error.name}`)
}
console.log(`typeof a revoked proxy is still ${typeof counter}`)
