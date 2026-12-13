//
// fill writes one value over a range and copyWithin copies a range inside the same array. Both
// change the array in place and return it.
//

console.log(new Array(5).fill(0).join(","))
console.log([1, 2, 3, 4, 5].fill(9, 1, 3).join(","))
console.log([1, 2, 3, 4, 5].fill(7, -2).join(","))
console.log([1, 2, 3].fill(4, 5).join(","))

const shared = new Array(2).fill({})
shared[0].marked = true
console.log(shared[1].marked)

console.log([1, 2, 3, 4, 5].copyWithin(0, 3).join(","))
console.log([1, 2, 3, 4, 5].copyWithin(1, 0, 3).join(","))
console.log([1, 2, 3, 4, 5].copyWithin(-2, 0).join(","))
console.log([1, 2, 3, 4, 5].copyWithin(2, -3, -1).join(","))

const array = [1, 2, 3]
console.log(array.fill(0) === array, array.copyWithin(0, 1) === array)
