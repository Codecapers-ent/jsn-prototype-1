//
// JSX elements with the default factory: each becomes a call of React.createElement with the tag,
// an object of the attributes or null, and the children. This React prints what it is called with.
//

type Props = Record<string, unknown> | null

const React = {
  createElement(tag: unknown, props: Props, ...children: unknown[]): string {
    const name = typeof tag === "function" ? tag.name : String(tag)
    return name + JSON.stringify(props) + "[" + children.join(",") + "]"
  },
}

function Badge(): string {
  return "badge"
}

const ui = { Panel: function Panel(): string { return "panel" } }
const label: string = "total"
const rest = { role: "note", hidden: false }

console.log(<br />)
console.log(<p id="first" class='quoted'>Hello</p>)
console.log(<input disabled value={1 + 2} data-kind="number" aria:label={label} />)
console.log(<div {...rest} title="t">{label}: {3 * 4}</div>)
console.log(<Badge />)
console.log(<ui.Panel open />)
console.log(<my-element>{/* nothing here */}</my-element>)
console.log(
  <section>
    first line
    second   line
    <b>bold</b> and {label}
  </section>
)
console.log(<ul>{[1, 2].map((n: number) => <li>{n}</li>)}</ul>)

// In a .tsx file, `<T,>`, `<T extends ...>` and `<const T,>` before a parameter list start an arrow
// function and no element.
const same = <T,>(value: T): T => value
const pair = <T, U>(first: T, second: U): string => `${first} ${second}`
const sized = <T extends { length: number }>(value: T): number => value.length
const kept = <const T,>(value: T): T => value
const later = async <T,>(value: T): Promise<T> => value
const T = "tag"
console.log(same(1), pair("a", 2), sized([1, 2, 3]), kept("k"))
console.log(<T extends="attribute">text</T>)
later("later").then((value) => console.log(value))
