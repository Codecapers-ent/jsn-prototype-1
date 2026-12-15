// JSX with a custom factory function
//
// JSX: with the React emit, each element becomes a call to the factory the pragma names.
/** @jsx h */

type Child = string | number | Node
interface Node { tag: string; props: Record<string, unknown> | null; children: Child[] }

function h(tag: string, props: Record<string, unknown> | null, ...children: Child[]): Node {
  return { tag, props, children }
}

function render(node: Child): string {
  if (typeof node !== "object") return String(node)
  return "<" + node.tag + ">" + node.children.map(render).join("") + "</" + node.tag + ">"
}

const count: number = 3
const tree = <ul id="list"><li>one</li><li>{count}</li></ul>
console.log(render(tree), JSON.stringify(tree.props))
