// Builds, measures and slices strings the way a small text tool would.
const greeting = "Hello"
const name = 'world'
const sentence = greeting + ", " + name + "!"
console.log(sentence)
console.log("length:", sentence.length)
console.log("first and last characters:", sentence[0], sentence[sentence.length - 1])
console.log("charAt past the end is empty:", JSON.stringify(sentence.charAt(99)))
console.log("index past the end is", sentence[99])
console.log("slice:", sentence.slice(7), sentence.slice(-6, -1), sentence.substring(0, 5))
console.log("upper and lower:", sentence.toUpperCase(), sentence.toLowerCase())
console.log("search:", sentence.indexOf("o"), sentence.lastIndexOf("o"), sentence.includes("world"))
console.log("starts and ends:", sentence.startsWith("Hell"), sentence.endsWith("?"))
console.log("repeat and pad:", "ab".repeat(3), "7".padStart(3, "0"), "x".padEnd(4, "-") + "|")
console.log("trim:", "[" + "  spaced out  ".trim() + "]", "[" + "  left".trimStart() + "]")
console.log("split and join:", "a,b,,c".split(","), "one two three".split(" ").join("_"))
console.log("replace:", "cat hat bat".replace("at", "og"), "cat hat bat".replaceAll("at", "og"))
console.log("at:", sentence.at(-1), sentence.at(0))

let built = ""
for (let count = 1; count <= 5; count++) {
  built += count
}
console.log("built:", built)

const fixedText = "abc"
try {
  fixedText[0] = "z"
} catch (error) {
  console.log("assigning to a character throws a", error.name, "and the text stays", fixedText)
}
