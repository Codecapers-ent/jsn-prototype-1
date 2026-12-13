// Uses regular expression literals to test, match and replace text in a log line.
const line = "2024-03-15 ERROR [db] Connection refused (attempt 3)"
const datePattern = /(\d{4})-(\d{2})-(\d{2})/
const match = line.match(datePattern)
console.log(match[0], match[1], match[2], match[3], match.index)

console.log(/error/i.test(line), /^ERROR/.test(line))
const { groups } = line.match(/\[(?<module>\w+)\]/)
console.log("module:", groups.module)

console.log(line.replace(/\d/g, "#"))
console.log("words:", line.match(/[A-Za-z]+/g).length)
console.log("a b  c".split(/\s+/))

const global = /o/g
console.log(global.exec("foo boo").index, global.lastIndex, global.exec("foo boo").index)
console.log(/a.c/s.test("a\nc"), /a.c/.test("a\nc"))
console.log(/\u{1F600}/u.test("smile \u{1F600}"))
console.log(String(/x+/gi), /x+/gi.flags, /x+/.source)

const counts = {}
for (const [word] of "the cat and the hat".matchAll(/\b\w+\b/g)) {
  counts[word] = (counts[word] ?? 0) + 1
}
console.log(counts)
console.log("swap:", "Doe, Jane".replace(/(\w+), (\w+)/, "$2 $1"))
console.log("by function:", "3 apples and 12 pears".replace(/\d+/g, digits => String(Number(digits) * 2)))
