//
// Iterator.prototype[Symbol.dispose] calls an iterator's `return` method, if it has one, so
// iterators can be handed to a DisposableStack and closed early.
//

function* numbers() {
  try {
    yield 1
    yield 2
  } finally {
    console.log("generator closed")
  }
}

const iterator = numbers()
console.log(iterator.next().value)
iterator[Symbol.dispose]()
console.log(iterator.next())

const stack = new DisposableStack()
const second = stack.use(numbers())
console.log(second.next().value)
stack.dispose()

const plain = Object.create(Iterator.prototype)
console.log(plain[Symbol.dispose](), [1, 2].values()[Symbol.dispose]())
const method = Iterator.prototype[Symbol.dispose]
console.log(method.name, method.length)
