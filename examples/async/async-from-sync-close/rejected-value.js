//
// Runs a for await loop over a sync iterator whose second value is a rejected promise. The loop
// awaits each value, so the rejection is thrown out of the loop and caught after it.
//
// AsyncFromSyncIteratorContinuation closes the sync iterator when a value it yields is a rejected
// promise, so the loop prints "sync return called" before "caught bad", as node v24 does.
//

//
// Makes a sync iterable that yields 1, then a promise rejected with "bad", then 3, and prints when
// its return method is called.
//
function values() {
  let index = 0
  const items = [1, Promise.reject("bad"), 3]
  return {
    [Symbol.iterator]() {
      return {
        next() {
          index += 1
          return { value: items[index - 1], done: index > items.length }
        },
        return() {
          console.log("sync return called")
          return { done: true }
        },
      }
    },
  }
}

try {
  for await (const value of values()) {
    console.log(value)
  }
} catch (error) {
  console.log(`caught ${error}`)
}
console.log("after the loop")
