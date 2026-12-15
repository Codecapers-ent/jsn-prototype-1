// Optional and readonly properties, index signatures and extending interfaces
//
// Object Types: modifiers and signatures are erased; the objects are plain JavaScript.

interface Named { readonly name: string }
interface Employee extends Named { role?: string }
interface Scores { [player: string]: number }

const employee: Employee = { name: "Lin" }
const scores: Scores = { ada: 3 }
scores.grace = 5
const tuple: readonly [number, string] = [1, "one"]

console.log(employee.name, employee.role ?? "no role", Object.keys(scores).join(","), tuple[1])
