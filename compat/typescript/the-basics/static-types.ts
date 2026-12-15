// Static types are erased and the program runs unchanged
//
// The Basics: a typed function and a typed call run as the JavaScript without the types.

function greet(person: string, date: Date): string {
  return `Hello ${person}, today is ${date.getUTCFullYear()}!`
}

console.log(greet("Maddison", new Date(Date.UTC(2026, 0, 1))))
