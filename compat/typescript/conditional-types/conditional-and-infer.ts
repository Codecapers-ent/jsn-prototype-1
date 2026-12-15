// Conditional types and infer
//
// Conditional Types: `T extends U ? X : Y` and `infer` are erased.

type Flatten<Type> = Type extends Array<infer Item> ? Item : Type
type NameOrId<T extends number | string> = T extends number ? { id: T } : { name: T }

function flattenFirst<Type>(value: Type[]): Flatten<Type[]> {
  return value[0]
}

function create<T extends number | string>(value: T): NameOrId<T> {
  return (typeof value === "number" ? { id: value } : { name: value }) as NameOrId<T>
}

console.log(flattenFirst([4, 5]), JSON.stringify(create(1)), JSON.stringify(create("n")))
