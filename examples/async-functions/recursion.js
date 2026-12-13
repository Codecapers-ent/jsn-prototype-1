//
// Calls async functions recursively with an await at each level: a countdown, a sum over a tree
// whose children load later, a walk that visits the children of each node all at once, and a
// depth of a thousand awaits.
//

//
// Counts down to zero, awaiting before each step, and returns the steps in order.
//
async function countDown(from, steps = []) {
  steps.push(from)
  if (from === 0) {
    return steps
  }
  await null
  return countDown(from - 1, steps)
}

//
// The children of each node, as a store that loads them later would return them.
//
const children = {
  root: ["docs", "src"],
  docs: ["guide.md"],
  src: ["lib", "main.js"],
  lib: ["math.js", "text.js"],
  "guide.md": [],
  "main.js": [],
  "math.js": [],
  "text.js": [],
}

//
// The size of each file.
//
const sizes = { "guide.md": 120, "main.js": 40, "math.js": 75, "text.js": 30 }

//
// Returns the children of the node after a microtask.
//
async function loadChildren(node) {
  await null
  return children[node]
}

//
// Adds the sizes of every file under the node, one child after another, and prints each node with
// its depth as it visits it.
//
async function totalSize(node, depth = 0) {
  console.log(`${"  ".repeat(depth)}${node}`)
  const names = await loadChildren(node)
  if (names.length === 0) {
    return sizes[node]
  }
  let total = 0
  for (const name of names) {
    total += await totalSize(name, depth + 1)
  }
  return total
}

//
// Counts the nodes under the node, visiting the children of each node all at once.
//
async function countNodes(node) {
  const names = await loadChildren(node)
  const counts = await Promise.all(names.map((name) => countNodes(name)))
  return counts.reduce((sum, count) => sum + count, 1)
}

//
// Recurses to the depth with an await at every level, and returns the depth it reached.
//
async function deep(depth) {
  if (depth === 0) {
    return 0
  }
  return 1 + (await deep(depth - 1))
}

//
// Returns the nth Fibonacci number, keeping each promise so every number is worked out once.
//
const fibonacciPromises = new Map()
function fibonacci(index) {
  if (!fibonacciPromises.has(index)) {
    fibonacciPromises.set(index, (async () => {
      if (index < 2) {
        return index
      }
      return (await fibonacci(index - 1)) + (await fibonacci(index - 2))
    })())
  }
  return fibonacciPromises.get(index)
}

//
// Runs each recursive function and prints its result.
//
async function main() {
  console.log("countdown:", (await countDown(5)).join(" "))
  console.log("tree:")
  console.log("total size:", await totalSize("root"))
  console.log("node count:", await countNodes("root"))
  console.log("depth reached:", await deep(1000))
  console.log("fibonacci 50:", await fibonacci(50))
  console.log("promises kept:", fibonacciPromises.size)
}

main()
