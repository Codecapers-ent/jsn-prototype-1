// Explicit types on declarations and a non-null assertion
//
// The Basics: annotations and the `!` operator change nothing at run time.

const names: Array<string> = ["Ada", "Grace"]
const first: string = names.find(name => name.startsWith("G"))!
let maybe: string | null = null
maybe = first
console.log(first.length, maybe!.toUpperCase())
