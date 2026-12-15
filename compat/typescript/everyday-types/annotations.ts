// Type annotations on variables, parameters and return values
//
// Everyday Types: the annotations are erased, so the program runs as the JavaScript without them.

let count: number = 2
const label: string = "items"
const flags: boolean[] = [true, false]
const pair: [string, number] = ["a", 1]

function describe(value: number, unit: string = label): string {
  return value + " " + unit
}

const total: number | undefined = flags.length ? count * 2 : undefined
console.log(describe(count), describe(total ?? 0, "boxes"), pair.join("="))
