// this parameters, optional and rest parameters
//
// More on Functions: a `this` parameter is erased, so the function takes only its real ones.

interface Counter { count: number }
function increment(this: Counter, by: number = 1): number {
  this.count += by
  return this.count
}

function sum(label: string, ...numbers: number[]): string {
  return label + numbers.reduce((total, value) => total + value, 0)
}

const counter: Counter = { count: 0 }
console.log(increment.call(counter), increment.call(counter, 5), increment.length)
console.log(sum("total=", 1, 2, 3))
