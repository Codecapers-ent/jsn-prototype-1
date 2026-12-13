//
// Shows how Symbol.species picks the class that then makes. A subclass whose species getter
// returns Promise gets plain promises back from then, catch and finally, while its static
// methods still make the subclass. The constructor logs each call, so the output shows which
// operations construct the subclass, the await at the end included, since awaiting a promise
// of a subclass calls its then. The last lines show the species getter of Promise itself
// and its Symbol.toStringTag.
//

class Counted extends Promise {
  constructor(executor) {
    console.log("Counted constructor called")
    super(executor)
  }
}

class Plain extends Promise {
  static get [Symbol.species]() {
    return Promise
  }
}

//
// Returns the name of the class a promise was made by.
//
function kind(value) {
  if (value instanceof Counted) {
    return "Counted"
  }
  if (value instanceof Plain) {
    return "Plain"
  }
  return value instanceof Promise ? "Promise" : "not a promise"
}

console.log("making a Counted")
const counted = new Counted((resolve) => {
  resolve(1)
})
console.log("calling then on it")
const next = counted.then((value) => value + 1)
console.log(`then gave a ${kind(next)}`)

const plain = Plain.resolve(10)
console.log(`Plain.resolve gave a ${kind(plain)}`)
console.log(`then on a Plain gave a ${kind(plain.then((value) => value))}`)
console.log(`catch on a Plain gave a ${kind(plain.catch(() => 0))}`)
console.log(`finally on a Plain gave a ${kind(plain.finally(() => {}))}`)

console.log(`Promise[Symbol.species] === Promise: ${Promise[Symbol.species] === Promise}`)
console.log(`Counted[Symbol.species] === Counted: ${Counted[Symbol.species] === Counted}`)
const tag = Object.getOwnPropertyDescriptor(Promise.prototype, Symbol.toStringTag)
console.log(`Promise.prototype[Symbol.toStringTag]: ${tag.value}`)
console.log(`writable ${tag.writable}, enumerable ${tag.enumerable}`)
console.log(`configurable ${tag.configurable}`)
console.log(`Object.prototype.toString: ${Object.prototype.toString.call(counted)}`)

console.log(`next settled with ${await next}`)
