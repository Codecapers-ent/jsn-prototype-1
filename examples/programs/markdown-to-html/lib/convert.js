//
// Converts Markdown text to HTML, block by block, and builds a table of contents from the
// headings with an id for each one.
//

import { splitBlocks } from "./blocks.js"
import { convertInline, escapeHtml } from "./inline.js"

//
// Returns an id for the heading text: lower case, with every run of characters other than letters
// and digits turned into one hyphen.
//
export function slugOf(text) {
  return text
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, "-")
    .replace(/^-+|-+$/g, "")
}

//
// Returns the HTML of the Markdown and the headings it found, each with its level, text and id.
// Two headings with the same text get ids with -2, -3 and so on after the first.
//
export function convertMarkdown(markdown) {
  const html = []
  const headings = []
  const usedIds = new Map()
  for (const block of splitBlocks(markdown)) {
    switch (block.kind) {
      case "heading": {
        let id = slugOf(block.text)
        const uses = (usedIds.get(id) ?? 0) + 1
        usedIds.set(id, uses)
        if (uses > 1) {
          id = `${id}-${uses}`
        }
        headings.push({
          level: block.level,
          text: block.text,
          id,
        })
        html.push(`<h${block.level} id="${id}">${convertInline(block.text)}</h${block.level}>`)
        break
      }
      case "paragraph":
        html.push(`<p>${convertInline(block.text)}</p>`)
        break
      case "rule":
        html.push("<hr>")
        break
      case "code": {
        let attributes = ""
        if (block.language !== "") {
          attributes = ` class="language-${block.language}"`
        }
        html.push(`<pre><code${attributes}>${escapeHtml(block.lines.join("\n"))}</code></pre>`)
        break
      }
      case "quote":
        html.push(`<blockquote><p>${convertInline(block.items.join(" "))}</p></blockquote>`)
        break
      case "unordered":
      case "ordered": {
        let tag = "ul"
        let attributes = ""
        if (block.kind === "ordered") {
          tag = "ol"
          if (block.first !== 1) {
            attributes = ` start="${block.first}"`
          }
        }
        html.push(`<${tag}${attributes}>`)
        for (const item of block.items) {
          html.push(`  <li>${convertInline(item)}</li>`)
        }
        html.push(`</${tag}>`)
        break
      }
      default:
        throw new TypeError(`unknown block kind ${block.kind}`)
    }
  }
  return {
    html: html.join("\n"),
    headings,
  }
}

//
// Returns the table of contents as indented lines, one per heading, indented two spaces per level
// below the first.
//
export function tableOfContents(headings) {
  return headings.map(({ level, text, id }) => `${"  ".repeat(level - 1)}- ${text} (#${id})`)
}
