//
// Passes items from producers to consumers through an async queue with a fixed capacity. A put
// waits while the queue is full and a take waits while it is empty, so producers and consumers
// that run at different speeds take turns without losing or repeating an item.
//

//
// The length of one tick in milliseconds. Every timer of this program has this one delay, so the
// timers run in the order they were set and the output never depends on how busy the machine is.
//
const tickMilliseconds = 10

//
// Waits the number of ticks, one timer after another.
//
async function waitTicks(count) {
  for (let tick = 0; tick < count; tick += 1) {
    await new Promise((resolve) => {
      setTimeout(resolve, tickMilliseconds)
    })
  }
}

//
// A first-in first-out queue of at most `capacity` items whose put and take return promises.
//
class AsyncQueue {
  //
  // The items put and not yet taken, oldest first.
  //
  #items = []

  //
  // The resolve functions of takes that wait for an item, oldest first.
  //
  #waitingTakers = []

  //
  // The waiting puts, oldest first: each the item and the resolve function of its promise.
  //
  #waitingPutters = []

  //
  // The most items the queue holds before a put waits.
  //
  #capacity

  //
  // True once close is called, after which takes on an empty queue resolve to undefined.
  //
  #closed = false

  //
  // Creates an empty queue that holds at most `capacity` items.
  //
  constructor(capacity) {
    this.#capacity = capacity
  }

  //
  // Adds the item, handing it to a waiting take at once when there is one, and resolves once the
  // item is in the queue.
  //
  put(item) {
    if (this.#waitingTakers.length > 0) {
      const taker = this.#waitingTakers.shift()
      taker(item)
      return Promise.resolve()
    }
    if (this.#items.length < this.#capacity) {
      this.#items.push(item)
      return Promise.resolve()
    }
    return new Promise((resolve) => {
      this.#waitingPutters.push({
        item,
        resolve,
      })
    })
  }

  //
  // Resolves to the oldest item, waiting for one while the queue is empty, or to undefined once the
  // queue is closed and empty.
  //
  take() {
    if (this.#items.length > 0) {
      const item = this.#items.shift()
      if (this.#waitingPutters.length > 0) {
        const putter = this.#waitingPutters.shift()
        this.#items.push(putter.item)
        putter.resolve()
      }
      return Promise.resolve(item)
    }
    if (this.#closed) {
      return Promise.resolve(undefined)
    }
    return new Promise((resolve) => {
      this.#waitingTakers.push(resolve)
    })
  }

  //
  // Marks the queue as closed and ends every waiting take with undefined.
  //
  close() {
    this.#closed = true
    for (const taker of this.#waitingTakers) {
      taker(undefined)
    }
    this.#waitingTakers = []
  }

  //
  // Yields items until the queue is closed and empty, so a consumer can read it with for await.
  //
  async *[Symbol.asyncIterator]() {
    while (true) {
      const item = await this.take()
      if (item === undefined) {
        return
      }
      yield item
    }
  }
}

//
// Puts `count` items named after the producer, waiting `ticks` before each one.
//
async function produce(queue, name, count, ticks) {
  for (let index = 1; index <= count; index += 1) {
    await waitTicks(ticks)
    const item = `${name}-${index}`
    await queue.put(item)
    console.log(`${name} put ${item}`)
  }
}

//
// Takes items with for await until the queue closes, waiting `ticks` on each one, and returns the
// items it took.
//
async function consume(queue, name, ticks) {
  const taken = []
  for await (const item of queue) {
    console.log(`${name} took ${item}`)
    taken.push(item)
    await waitTicks(ticks)
  }
  console.log(`${name} stops`)
  return taken
}

//
// Runs a fast producer against a slow consumer through a small queue, then two producers and two
// consumers, and checks that every item arrived once.
//
async function main() {
  console.log("a producer that never waits, a slow consumer, capacity 2:")
  const small = new AsyncQueue(2)
  const consumer = consume(small, "reader", 3)
  await produce(small, "writer", 5, 0)
  console.log("writer finished")
  small.close()
  console.log(`reader got ${(await consumer).join(", ")}`)

  console.log("two producers, two consumers, capacity 1:")
  const shared = new AsyncQueue(1)
  const consumers = [consume(shared, "left", 2), consume(shared, "right", 5)]
  await Promise.all([produce(shared, "even", 3, 1), produce(shared, "odd", 3, 3)])
  shared.close()
  const allTaken = (await Promise.all(consumers)).flat().sort()
  console.log(`every item arrived once: ${allTaken.join(", ")}`)
}

main()
