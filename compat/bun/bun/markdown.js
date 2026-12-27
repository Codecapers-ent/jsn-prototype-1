// Behaviour: Bun.markdown, as HTML and through a renderer
//
// Turns one Markdown text into HTML and into text a program's own callbacks make.
//

const text = `# Title

Some **bold** and \`code\`, a [link](https://example.com).

- one
- two

| a | b |
| - | - |
| 1 | 2 |
`
console.log(Bun.markdown.html(text))
console.log(Bun.markdown.render(text, {
  heading: (children, { level }) => level + ":" + children + "\n",
  paragraph: children => children + "\n",
  strong: children => children.toUpperCase(),
  listItem: children => "* " + children + "\n",
}))
