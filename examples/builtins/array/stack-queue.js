//
// push, pop, shift and unshift use an array as a stack or a queue, reverse turns it around in
// place, and each returns either the new length or the element it removed.
//

const stack = []
console.log(stack.push(1), stack.push(2, 3), stack.join(","))
console.log(stack.pop(), stack.join(","))
console.log(stack.unshift(0), stack.unshift(-2, -1), stack.join(","))
console.log(stack.shift(), stack.join(","))
console.log([].pop(), [].shift())
console.log(stack.reverse().join(","), stack.join(","))

const queue = []
for (let index = 0; index < 1000; index++) {
  queue.push(index)
}
let total = 0
while (queue.length > 0) {
  total += queue.shift()
}
console.log(total)

const arrayLike = { length: 0 }
Array.prototype.push.call(arrayLike, "a", "b")
console.log(arrayLike.length, arrayLike[1])
