// Walks nested arrays and tree objects recursively: flattening, depth and a directory listing.
function flatten(items) {
  const result = []
  for (const item of items) {
    if (Array.isArray(item)) {
      result.push(...flatten(item))
    } else {
      result.push(item)
    }
  }
  return result
}
console.log(flatten([1, [2, [3, [4, [5]]]], 6, [[7]]]).join(","))

function depth(items) {
  if (!Array.isArray(items)) {
    return 0
  }
  let deepest = 0
  for (const item of items) {
    deepest = Math.max(deepest, depth(item))
  }
  return deepest + 1
}
console.log("depth:", depth([1, [2, [3]], []]))

const folder = {
  name: "project",
  children: [
    { name: "README.md", size: 120 },
    {
      name: "src",
      children: [
        { name: "main.js", size: 300 },
        { name: "lib", children: [{ name: "math.js", size: 80 }] },
      ],
    },
    { name: "empty", children: [] },
  ],
}

function list(node, indent = "") {
  const isFolder = Array.isArray(node.children)
  console.log(indent + node.name + (isFolder ? "/" : ` (${node.size})`))
  if (isFolder) {
    for (const child of node.children) {
      list(child, indent + "  ")
    }
  }
}
list(folder)

function totalSize(node) {
  if (!node.children) {
    return node.size
  }
  return node.children.reduce((sum, child) => sum + totalSize(child), 0)
}
console.log("total size:", totalSize(folder))
