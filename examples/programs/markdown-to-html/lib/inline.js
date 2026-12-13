//
// Converts the inline syntax of one line of Markdown to HTML: code spans, links, bold, italic and
// strikethrough, with every other character escaped. Code spans are cut out first so the other
// rules never touch their text.
//

//
// The HTML entity for each character that must be escaped in text.
//
const entities = new Map([
  ["&", "&amp;"],
  ["<", "&lt;"],
  [">", "&gt;"],
  ['"', "&quot;"],
])

//
// Returns the text with &, <, > and " replaced by their entities.
//
export function escapeHtml(text) {
  return text.replace(/[&<>"]/g, (character) => entities.get(character))
}

//
// The inline rules after escaping, in the order they apply. Each pattern uses named groups, so
// the replacement reads the parts by name.
//
const inlineRules = [
  {
    pattern: /\[(?<label>[^\]]+)\]\((?<url>[^)\s]+)\)/g,
    replace: ({ label, url }) => `<a href="${url}">${label}</a>`,
  },
  {
    pattern: /\*\*(?<text>[^*]+)\*\*/g,
    replace: ({ text }) => `<strong>${text}</strong>`,
  },
  {
    pattern: /(?<![\w*])[*_](?<text>[^*_]+)[*_](?![\w*])/g,
    replace: ({ text }) => `<em>${text}</em>`,
  },
  {
    pattern: /~~(?<text>.+?)~~/g,
    replace: ({ text }) => `<del>${text}</del>`,
  },
]

//
// Returns the HTML for one line of inline Markdown.
//
export function convertInline(line) {
  const codeSpans = []
  const withoutCode = line.replace(/`([^`]+)`/g, (match, code) => {
    codeSpans.push(`<code>${escapeHtml(code)}</code>`)
    return `\u0000${codeSpans.length - 1}\u0000`
  })
  let html = escapeHtml(withoutCode)
  for (const { pattern, replace } of inlineRules) {
    html = html.replace(pattern, (...args) => replace(args.at(-1)))
  }
  return html.replace(/\u0000(\d+)\u0000/g, (match, index) => codeSpans[Number(index)])
}
