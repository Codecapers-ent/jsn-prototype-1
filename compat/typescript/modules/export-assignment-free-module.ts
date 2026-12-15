// A module with only exports of values and types
//
// Modules: `export { type X, y }` keeps the values and drops the types.

type Kind = "a" | "b"
const kinds: Kind[] = ["a", "b"]
function count(): number {
  return kinds.length
}

export { type Kind, kinds, count }
console.log(count(), kinds.join("|"))
