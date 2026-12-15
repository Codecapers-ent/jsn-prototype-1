// Explicit type arguments on calls and new expressions
//
// Generics: `f<T>(x)` and `new Map<K, V>()` run as calls without the type arguments.

function identity<Type>(value: Type): Type {
  return value
}

const map = new Map<string, number>([["a", 1]])
const set = new Set<string>()
set.add(identity<string>("value"))
const parse = JSON.parse as <Type>(text: string) => Type
console.log(identity<number>(5), map.get("a"), [...set][0], parse<{ n: number }>('{"n":2}').n)
