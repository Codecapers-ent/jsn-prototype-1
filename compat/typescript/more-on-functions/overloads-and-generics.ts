// Function overloads, generic functions and call signatures
//
// More on Functions: overload signatures without bodies are erased.

function makeDate(timestamp: number): Date
function makeDate(year: number, month: number, day: number): Date
function makeDate(yearOrTimestamp: number, month?: number, day?: number): Date {
  if (month !== undefined && day !== undefined) {
    return new Date(Date.UTC(yearOrTimestamp, month, day))
  }
  return new Date(yearOrTimestamp)
}

function firstElement<Type>(items: Type[]): Type | undefined {
  return items[0]
}

type Describable = { (value: number): string; label: string }
const describe = ((value: number) => "n=" + value) as Describable
describe.label = "describer"

console.log(makeDate(0).toISOString(), makeDate(2026, 1, 3).toISOString())
console.log(firstElement(["a", "b"]), describe(5), describe.label)
