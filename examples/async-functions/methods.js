//
// Defines async methods on an object literal and in a class, among them static, private and
// static private ones, and a getter that returns a promise, and shows that this stays the object
// or the class across each await.
//

//
// Waits one turn of the microtask queue and returns the value.
//
async function later(value) {
  await null
  return value
}

const shelf = {
  label: "shelf",
  books: ["Dune", "Emma"],
  async count() {
    await later()
    return `${this.label} holds ${this.books.length} books`
  },
  async *titles() {
    for (const book of this.books) {
      yield await later(book.toUpperCase())
    }
  },
  addLater: async function (book) {
    await later()
    this.books.push(book)
    return this.books.length
  },
  "with spaces": async function () {
    return "a quoted method name"
  },
}

//
// Tracks the stock of one product. Its counts change only after a wait, like a store behind a
// network.
//
class Warehouse {
  //
  // Counts every warehouse opened with open.
  //
  static #opened = 0

  //
  // The number of items in stock.
  //
  #stock = 0

  //
  // The name the log lines print.
  //
  name

  //
  // Sets the name of the warehouse.
  //
  constructor(name) {
    this.name = name
  }

  //
  // Adds the amount through the private method and returns the new stock.
  //
  async receive(amount) {
    await this.#store(amount)
    return this.#stock
  }

  //
  // Adds the amount after a wait.
  //
  async #store(amount) {
    await later()
    this.#stock += amount
  }

  //
  // Removes the amount after a wait, or rejects when the stock is too small.
  //
  async ship(amount) {
    await later()
    if (amount > this.#stock) {
      throw new Error(`${this.name} has only ${this.#stock}`)
    }
    this.#stock -= amount
    return this.#stock
  }

  //
  // Returns a promise of the stock, from a getter, since a getter itself cannot be async.
  //
  get stockLater() {
    return later(this.#stock)
  }

  //
  // Opens a warehouse with a first delivery and counts it through the static private method.
  //
  static async open(name, amount) {
    const warehouse = new this(name)
    await warehouse.receive(amount)
    await Warehouse.#count()
    return warehouse
  }

  //
  // Adds one to the count of opened warehouses after a wait.
  //
  static async #count() {
    await later()
    Warehouse.#opened += 1
  }

  //
  // Returns the count of opened warehouses.
  //
  static get opened() {
    return Warehouse.#opened
  }
}

//
// Calls each method and prints what it returned.
//
async function main() {
  console.log(await shelf.count())
  console.log("after addLater:", await shelf.addLater("Ulysses"))
  for await (const title of shelf.titles()) {
    console.log("title:", title)
  }
  console.log(await shelf["with spaces"]())

  const north = await Warehouse.open("north", 10)
  const south = await Warehouse.open("south", 3)
  console.log("opened:", Warehouse.opened)
  console.log("north ships 4, left:", await north.ship(4))
  console.log("south receives 5, now:", await south.receive(5))
  console.log("stock getter:", await north.stockLater, await south.stockLater)
  try {
    await south.ship(100)
  } catch (error) {
    console.log("ship failed:", error.message)
  }
  const unbound = north.ship
  try {
    await unbound(1)
  } catch (error) {
    console.log("a method called without its object rejects with a", error.name)
  }
  console.log("method names:", shelf.count.name, shelf.addLater.name, Warehouse.open.name)
}

main()
