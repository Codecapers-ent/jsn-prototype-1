//
// Counts how often items occur and picks the most common ones, breaking ties by the item's text,
// so the report is the same on every run.
//

//
// Returns a Map from each item to the number of times it occurs, in the order items first occur.
//
export function countItems(items) {
  const counts = new Map()
  for (const item of items) {
    counts.set(item, (counts.get(item) ?? 0) + 1)
  }
  return counts
}

//
// Compares two [item, count] entries: higher count first, then the item's text in code unit
// order.
//
function compareEntries([leftItem, leftCount], [rightItem, rightCount]) {
  if (leftCount !== rightCount) {
    return rightCount - leftCount
  }
  if (leftItem < rightItem) {
    return -1
  }
  if (leftItem > rightItem) {
    return 1
  }
  return 0
}

//
// Returns the `limit` most common [item, count] entries of the counts.
//
export function mostCommon(counts, limit) {
  return [...counts.entries()].sort(compareEntries).slice(0, limit)
}

//
// Returns the pairs of neighbouring words, each as "first second".
//
export function bigramsOf(words) {
  const bigrams = []
  for (let index = 0; index + 1 < words.length; index += 1) {
    bigrams.push(`${words[index]} ${words[index + 1]}`)
  }
  return bigrams
}

//
// Groups the words by their length and returns a Map from each length to its number of words,
// shortest first.
//
export function lengthHistogram(words) {
  const byLength = Map.groupBy(words, (word) => word.length)
  const sortedLengths = [...byLength.keys()].sort((left, right) => left - right)
  return new Map(sortedLengths.map((length) => [length, byLength.get(length).length]))
}
