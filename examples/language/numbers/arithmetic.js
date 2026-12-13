// Adds, subtracts, multiplies and divides a few numbers, and shows the order of operations.
const price = 12.5
const quantity = 4
const discount = 7

console.log("subtotal:", price * quantity)
console.log("after discount:", price * quantity - discount)
console.log("average of three:", (3 + 4 + 8) / 3)
console.log("precedence:", 2 + 3 * 4, (2 + 3) * 4)
console.log("exponent:", 2 ** 10, 2 ** -2, (-2) ** 3)
console.log("right associative:", 2 ** 3 ** 2)
console.log("unary minus:", -price, - -price)
console.log("unary plus on a string:", +"42", +"3.5e2", +"", +" 17 ")
console.log("string to number fails:", +"twelve")

let counter = 10
counter += 5
counter -= 3
counter *= 2
counter /= 4
counter **= 2
console.log("compound assignments:", counter)

let index = 0
console.log("postfix:", index++, index++, index)
console.log("prefix:", ++index, --index, index)
