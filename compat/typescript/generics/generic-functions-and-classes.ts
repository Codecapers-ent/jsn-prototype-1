// Generic functions, generic classes and generic constraints
//
// Generics: type parameters and `extends` constraints are erased.

function longest<Type extends { length: number }>(a: Type, b: Type): Type {
  return a.length >= b.length ? a : b
}

class Stack<Item> {
  private items: Item[] = []
  push(item: Item): this {
    this.items.push(item)
    return this
  }
  pop(): Item | undefined {
    return this.items.pop()
  }
}

function getProperty<Type, Key extends keyof Type>(object: Type, key: Key): Type[Key] {
  return object[key]
}

const stack = new Stack<number>().push(1).push(2)
console.log(longest("abc", "de"), longest([1, 2], [3]).length, stack.pop())
console.log(getProperty({ a: 1, b: "two" }, "b"))
