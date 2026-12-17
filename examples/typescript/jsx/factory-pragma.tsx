/** @jsx h */
//
// A `@jsx` comment names the factory each element calls, here h, which builds a tree that render
// turns into HTML.
//

type Child = string | number | Element | Child[]
interface Element { tag: string; props: Record<string, unknown> | null; children: Child[] }

function h(tag: string, props: Record<string, unknown> | null, ...children: Child[]): Element {
  return { tag, props, children }
}

function render(child: Child): string {
  if (typeof child !== "object") {
    return String(child)
  }
  if (Array.isArray(child)) {
    return child.map(render).join("")
  }
  const attributes = Object.entries(child.props ?? {})
    .map(([name, value]) => " " + name + '="' + String(value) + '"')
    .join("")
  const inner = child.children.map(render).join("")
  return "<" + child.tag + attributes + ">" + inner + "</" + child.tag + ">"
}

const items: string[] = ["tea", "milk", "bread"]
const list = (
  <ul class="shopping">
    {items.map((item: string, index: number) => <li data-index={index}>{item}</li>)}
  </ul>
)
console.log(render(list))
console.log(list.children.length, JSON.stringify(list.props))
