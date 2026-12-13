// Counts words and letters in a paragraph and prints the most common ones.
const text = `the quick brown fox jumps over the lazy dog and the dog sleeps
while the fox runs into the woods and the quick fox hides`

const counts = {}
for (const word of text.split(/\s+/)) {
  if (word === "") {
    continue
  }
  counts[word] = (counts[word] || 0) + 1
}

const entries = Object.entries(counts)
entries.sort((first, second) => second[1] - first[1] || (first[0] < second[0] ? -1 : 1))
for (const [word, count] of entries.slice(0, 5)) {
  console.log(word.padEnd(6) + " " + "*".repeat(count) + " " + count)
}

let vowels = 0
let consonants = 0
for (const character of text) {
  if ("aeiou".includes(character)) {
    vowels++
  } else if (character >= "a" && character <= "z") {
    consonants++
  }
}
console.log(`vowels: ${vowels}, consonants: ${consonants}`)

function capitalize(word) {
  return word.length === 0 ? word : word[0].toUpperCase() + word.slice(1)
}
console.log(text.split("\n")[0].split(" ").map(capitalize).join(" "))
