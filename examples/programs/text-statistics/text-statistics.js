//
// Prints a report of statistics about a built-in text: counts of paragraphs, sentences, words and
// characters, the most common words, letters and word pairs, a histogram of word lengths, and a
// few curiosities.
//

import { sampleText } from "./lib/sample-text.js"
import { paragraphsOf, sentencesOf, wordsOf, numbersOf, isPalindrome } from "./lib/words.js"
import { countItems, mostCommon, bigramsOf, lengthHistogram } from "./lib/frequency.js"
import { printHeading, printValue, printBars, printRanking } from "./lib/report.js"

//
// Words too common to be worth ranking.
//
const stopWords = new Set(["a", "and", "the", "it", "is", "of", "in", "to", "an", "at", "on"])
stopWords.add("one")

const paragraphs = paragraphsOf(sampleText)
const sentences = sentencesOf(sampleText)
const words = wordsOf(sampleText)
const wordCounts = countItems(words)
const letters = words.join("")

printHeading("Counts")
printValue("paragraphs", paragraphs.length)
printValue("sentences", sentences.length)
printValue("words", words.length)
printValue("distinct words", wordCounts.size)
printValue("UTF-16 code units", sampleText.length)
printValue("code points", [...sampleText].length)
printValue("lines", sampleText.split("\n").length)
printValue("numbers", numbersOf(sampleText).join(", "))
printValue("questions", sentences.filter((sentence) => sentence.endsWith("?")).length)
printValue("exclamations", sentences.filter((sentence) => sentence.endsWith("!")).length)

printHeading("Averages")
printValue("letters per word", (letters.length / words.length).toFixed(2))
printValue("words per sentence", (words.length / sentences.length).toFixed(2))
const paragraphWordCounts = paragraphs.map((paragraph) => wordsOf(paragraph).length)
printValue("words per paragraph", paragraphWordCounts.join(" / "))

printHeading("Most common words")
const interesting = new Map([...wordCounts].filter(([word]) => !stopWords.has(word)))
printRanking(mostCommon(interesting, 8), words.length)

printHeading("Most common letters")
printRanking(mostCommon(countItems(letters), 6), letters.length)

printHeading("Most common word pairs")
printRanking(mostCommon(countItems(bigramsOf(words)), 5), words.length - 1)

printHeading("Word lengths")
printBars(lengthHistogram(words), 30)

printHeading("Curiosities")
const longest = [...wordCounts.keys()].sort((left, right) => right.length - left.length)
printValue("longest words", longest.slice(0, 3).join(", "))
printValue("palindromes", [...new Set(words.filter(isPalindrome))].join(", "))
printValue("words used once", [...wordCounts.values()].filter((count) => count === 1).length)
printValue("non-ASCII words", words.filter((word) => /[^\x00-\x7F]/.test(word)).join(", "))
printValue("emoji", sampleText.match(/\p{Extended_Pictographic}/gu).join(" "))
const capitalized = new Set(sampleText.match(/\b[A-Z][a-z]+\b/g))
printValue("capitalized words", [...capitalized].sort().join(" "))
printValue("first sentence", sentences[0])
printValue("last sentence", sentences.at(-1))
printValue("shouted", sentences.at(-2).toUpperCase())
