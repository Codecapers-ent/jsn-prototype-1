//
// Keeps products by SKU, each one a validated record, and moves stock in and out. Every operation
// goes through the audit log proxy.
//

import { productSchema } from "./schema.js"
import { createValidated, withAuditLog } from "./validated.js"

//
// The products of a store and the log of operations on them.
//
export class Inventory {
  //
  // Every product by SKU, each a validating proxy.
  //
  #products = new Map()

  //
  // One line per operation, in order.
  //
  auditLog = []

  //
  // Wraps each operation in the audit log proxy.
  //
  constructor() {
    this.addProduct = withAuditLog(this.addProduct, this.auditLog)
    this.receive = withAuditLog(this.receive, this.auditLog)
    this.ship = withAuditLog(this.ship, this.auditLog)
  }

  //
  // Adds a product and returns its validated record. Throws a ValidationError for a record that
  // breaks the schema and a RangeError for a SKU already in use.
  //
  addProduct(record) {
    const product = createValidated(productSchema, {
      ...record,
      _addedOrder: this.#products.size + 1,
    })
    if (this.#products.has(product.sku)) {
      throw new RangeError(`${product.sku} is already in the inventory`)
    }
    this.#products.set(product.sku, product)
    return product
  }

  //
  // Returns the product of the SKU. Throws a RangeError when there is none.
  //
  product(sku) {
    const product = this.#products.get(sku)
    if (product === undefined) {
      throw new RangeError(`no product has the SKU ${sku}`)
    }
    return product
  }

  //
  // Adds the count to the product's stock and returns the new quantity.
  //
  receive(sku, count) {
    const product = this.product(sku)
    product.quantity += count
    return product.quantity
  }

  //
  // Takes the count from the product's stock and returns the new quantity. The proxy refuses a
  // quantity below zero, so shipping more than the stock throws.
  //
  ship(sku, count) {
    const product = this.product(sku)
    product.quantity -= count
    return product.quantity
  }

  //
  // Returns the products whose quantity is at or below their reorder level, by SKU.
  //
  lowStock() {
    return [...this.#products.values()]
      .filter((product) => "reorderLevel" in product && product.quantity <= product.reorderLevel)
      .map((product) => product.sku)
      .sort()
  }

  //
  // Returns the value of the stock of every product in cents.
  //
  stockValueCents() {
    let total = 0
    for (const product of this.#products.values()) {
      total += product.priceCents * product.quantity
    }
    return total
  }

  //
  // Yields every product in the order it was added.
  //
  *[Symbol.iterator]() {
    yield* this.#products.values()
  }
}
