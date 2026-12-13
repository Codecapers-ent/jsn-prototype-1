//
// Prints a parsed tree in prefix notation with every group in parentheses, so the report shows how
// the parser grouped the operators.
//

//
// Returns the prefix form of the node and everything below it.
//
export function printTree(node) {
  switch (node.type) {
    case "number":
      return String(node.value)
    case "variable":
      return node.name
    case "unary":
      return `(neg ${printTree(node.operand)})`
    case "binary":
      return `(${node.operator} ${printTree(node.left)} ${printTree(node.right)})`
    case "call":
      return `(${[node.name, ...node.args.map(printTree)].join(" ")})`
    case "assign":
      return `(set ${node.name} ${printTree(node.value)})`
    default:
      throw new TypeError(`unknown node type ${node.type}`)
  }
}
