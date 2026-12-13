// Checks phrases for palindromes and reverses strings in a few different ways.
function reverse(text) {
  let reversed = ""
  for (let position = text.length - 1; position >= 0; position--) {
    reversed += text[position]
  }
  return reversed
}

function isPalindrome(phrase) {
  const letters = phrase.toLowerCase().split("").filter(character => character >= "a" && character <= "z").join("")
  return letters === reverse(letters)
}

const phrases = ["A man, a plan, a canal: Panama", "Hello", "Was it a car or a cat I saw?", "", "ab"]
for (const phrase of phrases) {
  console.log(JSON.stringify(phrase), isPalindrome(phrase) ? "is a palindrome" : "is not a palindrome")
}

console.log(reverse("stressed"))
console.log([..."drawer"].reverse().join(""))
console.log("racecar".split("").every((character, position, all) => character === all[all.length - 1 - position]))
