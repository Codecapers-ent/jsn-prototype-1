//
// Splits Markdown into blocks: headings, paragraphs, lists, block quotes, fenced code and
// horizontal rules. Each block is an object with a kind and the lines or items it holds.
//

//
// The patterns that start each kind of block, tried in this order on a line.
//
const blockStarts = {
  fence: /^```(?<language>\w*)\s*$/,
  heading: /^(?<marks>#{1,6})\s+(?<text>.+?)\s*#*$/,
  rule: /^(?:-{3,}|\*{3,})\s*$/,
  quote: /^>\s?(?<text>.*)$/,
  unordered: /^\s*[-*+]\s+(?<text>.+)$/,
  ordered: /^\s*(?<number>\d+)[.)]\s+(?<text>.+)$/,
}

//
// Returns the name of the first block pattern that matches the line and the match, or undefined
// for a line of a paragraph.
//
function matchBlockStart(line) {
  for (const [kind, pattern] of Object.entries(blockStarts)) {
    const match = pattern.exec(line)
    if (match !== null) {
      return {
        kind,
        groups: match.groups ?? {},
      }
    }
  }
  return undefined
}

//
// Yields the blocks of the Markdown text in order.
//
export function* splitBlocks(text) {
  const lines = text.split("\n")
  let index = 0
  while (index < lines.length) {
    const line = lines[index]
    if (line.trim() === "") {
      index += 1
      continue
    }
    const start = matchBlockStart(line)
    if (start?.kind === "fence") {
      const code = []
      index += 1
      while (index < lines.length && !/^```\s*$/.test(lines[index])) {
        code.push(lines[index])
        index += 1
      }
      index += 1
      yield {
        kind: "code",
        language: start.groups.language,
        lines: code,
      }
      continue
    }
    if (start?.kind === "heading") {
      index += 1
      yield {
        kind: "heading",
        level: start.groups.marks.length,
        text: start.groups.text,
      }
      continue
    }
    if (start?.kind === "rule") {
      index += 1
      yield {
        kind: "rule",
      }
      continue
    }
    if (start?.kind === "quote" || start?.kind === "unordered" || start?.kind === "ordered") {
      const items = []
      let first
      while (index < lines.length) {
        const next = matchBlockStart(lines[index])
        if (next?.kind !== start.kind) {
          break
        }
        first ??= next.groups.number
        items.push(next.groups.text)
        index += 1
      }
      yield {
        kind: start.kind,
        items,
        first: Number(first ?? 1),
      }
      continue
    }
    const paragraph = []
    while (index < lines.length) {
      const paragraphLine = lines[index]
      if (paragraphLine.trim() === "" || matchBlockStart(paragraphLine) !== undefined) {
        break
      }
      paragraph.push(paragraphLine.trim())
      index += 1
    }
    yield {
      kind: "paragraph",
      text: paragraph.join(" "),
    }
  }
}
