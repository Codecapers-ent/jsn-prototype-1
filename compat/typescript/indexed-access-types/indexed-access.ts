// Indexed access types
//
// Indexed Access Types: `Type["key"]` and `Array[number]` are erased.

const people = [{ name: "Ada", age: 36 }, { name: "Alan", age: 41 }]
type Person = (typeof people)[number]
type Age = Person["age"]
const ages: Age[] = people.map((person: Person) => person.age)
console.log(ages.join(","))
