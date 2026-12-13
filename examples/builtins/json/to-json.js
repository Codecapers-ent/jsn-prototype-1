//
// An object's toJSON method decides what JSON.stringify writes for it, and receives the key it is
// written under.
//

class Temperature {
  constructor(celsius) {
    this.celsius = celsius
  }
  toJSON(key) {
    return { key, fahrenheit: (this.celsius * 9) / 5 + 32 }
  }
}
console.log(JSON.stringify({ today: new Temperature(20), list: [new Temperature(-40)] }))
console.log(JSON.stringify(new Temperature(100)))
console.log(JSON.stringify({ value: { toJSON: () => undefined } }))
console.log(JSON.stringify({ toJSON: () => "whole object" }))
console.log(JSON.stringify({ toJSON: "not a function", x: 1 }))

const date = new Date(Date.UTC(1999, 11, 31, 23, 59, 59))
console.log(date.toJSON(), JSON.stringify([date]))
console.log(new Date(NaN).toJSON(), JSON.stringify(new Date(NaN)))
