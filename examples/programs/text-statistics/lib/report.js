//
// Formats the parts of the report: aligned label and value lines, bar charts and ranked lists.
//

//
// Prints a section heading.
//
export function printHeading(title) {
  console.log("")
  console.log(title)
  console.log("=".repeat(title.length))
}

//
// Prints the label padded to a fixed width, then the value.
//
export function printValue(label, value) {
  console.log(`${`${label}:`.padEnd(26)}${value}`)
}

//
// Prints one bar per entry of the Map, scaled so the largest count is `width` characters long.
//
export function printBars(counts, width) {
  const largest = Math.max(...counts.values())
  for (const [key, count] of counts) {
    const bar = "#".repeat(Math.max(1, Math.round((count / largest) * width)))
    console.log(`${String(key).padStart(3)} | ${bar} ${count}`)
  }
}

//
// Prints the entries as a numbered list with each count and its share of the total in percent.
//
export function printRanking(entries, total) {
  for (const [index, [item, count]] of entries.entries()) {
    const share = ((count / total) * 100).toFixed(1)
    const rank = String(index + 1).padStart(2)
    console.log(`${rank}. ${item.padEnd(14)} ${String(count).padStart(3)}  ${share.padStart(5)}%`)
  }
}
