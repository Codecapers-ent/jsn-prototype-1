// Structural typing, assignment between compatible types and satisfies
//
// Type Compatibility: assignments checked by structure, and `satisfies`, are erased.

interface Pet { name: string }
class Dog {
  constructor(public name: string, public breed: string) {}
}

let pet: Pet = new Dog("Bo", "beagle")
const handler: (value: string, index: number) => void = (value: string) => {}
const palette = { red: [255, 0, 0], green: "#00ff00" } satisfies Record<string, string | number[]>
pet = { name: "Mia" }
console.log(pet.name, handler.length, palette.green.toUpperCase(), palette.red.length)
