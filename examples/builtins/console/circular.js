//
// console.log with objects that refer to themselves: the top object is marked <ref *1> and each
// reference back to it prints as [Circular *1].
//

const node = { name: "root", children: [] }
node.self = node
node.children.push({ name: "child", parent: node })
console.log(node)

const list = [1, 2]
list.push(list)
console.log(list)

const first = { name: "first" }
const second = { name: "second", first }
first.second = second
console.log(first)
console.log([first, second])

const map = new Map()
map.set("me", map)
console.log(map)

const shared = { value: 1 }
console.log({ a: shared, b: shared })
