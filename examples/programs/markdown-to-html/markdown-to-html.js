//
// Converts a built-in Markdown document to HTML with a small converter built on regular
// expressions, then prints the HTML, a table of contents from its headings, and a few checks of
// the inline rules on their own.
//

import { convertMarkdown, tableOfContents, slugOf } from "./lib/convert.js"
import { convertInline } from "./lib/inline.js"

//
// The document to convert. Its backticks and the dollar sign of the fenced code are escaped, so
// the template literal keeps them as text.
//
const document = `# Release notes

Version **2.0** brings _faster_ builds and a [new guide](https://example.com/guide).

## What changed

- The parser reads **every** module once
- Errors point at the \`line\` and column
* Old flags are ~~kept~~ removed

## Upgrading

1. Read the guide
2. Run \`jsn --version\` to check
3. Rebuild with <care> & patience

5. A list can start at five
6. And go on

> Upgrading takes _minutes_, not hours.
> Every program keeps working.

---

## What changed

The same heading twice gets a second id.

\`\`\`js
const answer = 6 * 7 // <b>not bold</b>
console.log(\`answer: \${answer}\`)
\`\`\`

Thanks to everyone who sent a fix.`

const { html, headings } = convertMarkdown(document)
console.log(html)
console.log("")
console.log("Table of contents:")
for (const line of tableOfContents(headings)) {
  console.log(line)
}

console.log("")
console.log("Inline checks:")
for (const line of [
  "plain text with <tags> & \"quotes\"",
  "**bold** and *italic* and _also italic_",
  "snake_case_names stay as they are",
  "`code with **stars**` stays literal",
  "[a link](https://example.com/a?b=1&c=2) in a sentence",
  "~~gone~~ and **nested _italic_ inside bold**",
]) {
  console.log(`${line}`)
  console.log(`  => ${convertInline(line)}`)
}
const headingTexts = ["Hello, World!", "  Spaces  around  ", "Café crème", "Version 2.0"]
console.log(`slugs: ${headingTexts.map(slugOf).join(" | ")}`)
