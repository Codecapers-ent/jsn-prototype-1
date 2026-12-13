//
// Splits text into paragraphs, sentences and words. A word is a run of letters, with an
// apostrophe allowed inside, so numbers and punctuation are not words.
//

//
// Returns the paragraphs of the text: the parts between blank lines, each with its lines joined by
// spaces.
//
export function paragraphsOf(text) {
  return text
    .split(/\n\s*\n/)
    .map((paragraph) => paragraph.replace(/\s+/g, " ").trim())
    .filter((paragraph) => paragraph.length > 0)
}

//
// Returns the sentences of the text: runs that end in a full stop, a question mark or an
// exclamation mark, or the end of the text.
//
export function sentencesOf(text) {
  const flat = text.replace(/\s+/g, " ")
  return [...flat.matchAll(/[^.!?]+[.!?]*/g)]
    .map((match) => match[0].trim())
    .filter((sentence) => /\p{L}/u.test(sentence))
}

//
// Returns the words of the text in lower case, in the order they appear.
//
export function wordsOf(text) {
  return (text.match(/\p{L}+(?:'\p{L}+)*/gu) ?? []).map((word) => word.toLowerCase())
}

//
// Returns the numbers written in the text, as numbers.
//
export function numbersOf(text) {
  return Array.from(text.matchAll(/\b\d+\b/g), (match) => Number(match[0]))
}

//
// Returns whether the word reads the same backwards, for words of at least three letters.
//
export function isPalindrome(word) {
  if (word.length < 3) {
    return false
  }
  return word === [...word].reverse().join("")
}
