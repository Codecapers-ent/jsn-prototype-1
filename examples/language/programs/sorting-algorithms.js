// Sorts the same arrays with hand-written algorithms and checks each against the others.
function bubbleSort(input) {
  const items = [...input]
  for (let end = items.length - 1; end > 0; end--) {
    let swapped = false
    for (let index = 0; index < end; index++) {
      if (items[index] > items[index + 1]) {
        ;[items[index], items[index + 1]] = [items[index + 1], items[index]]
        swapped = true
      }
    }
    if (!swapped) {
      break
    }
  }
  return items
}

function insertionSort(input) {
  const items = [...input]
  for (let index = 1; index < items.length; index++) {
    const current = items[index]
    let position = index - 1
    while (position >= 0 && items[position] > current) {
      items[position + 1] = items[position]
      position--
    }
    items[position + 1] = current
  }
  return items
}

function selectionSort(input) {
  const items = [...input]
  for (let start = 0; start < items.length; start++) {
    let smallest = start
    for (let index = start + 1; index < items.length; index++) {
      if (items[index] < items[smallest]) {
        smallest = index
      }
    }
    ;[items[start], items[smallest]] = [items[smallest], items[start]]
  }
  return items
}

function mergeSort(items) {
  if (items.length <= 1) {
    return items
  }
  const middle = items.length >> 1
  const left = mergeSort(items.slice(0, middle))
  const right = mergeSort(items.slice(middle))
  const merged = []
  let leftIndex = 0
  let rightIndex = 0
  while (leftIndex < left.length && rightIndex < right.length) {
    merged.push(left[leftIndex] <= right[rightIndex] ? left[leftIndex++] : right[rightIndex++])
  }
  return merged.concat(left.slice(leftIndex), right.slice(rightIndex))
}

function quickSort(items) {
  if (items.length <= 1) {
    return items
  }
  const [pivot, ...rest] = items
  return [...quickSort(rest.filter(item => item < pivot)), pivot, ...quickSort(rest.filter(item => item >= pivot))]
}

function heapSort(input) {
  const items = [...input]
  function siftDown(start, end) {
    let root = start
    while (2 * root + 1 < end) {
      let child = 2 * root + 1
      if (child + 1 < end && items[child] < items[child + 1]) {
        child++
      }
      if (items[root] >= items[child]) {
        return
      }
      ;[items[root], items[child]] = [items[child], items[root]]
      root = child
    }
  }
  for (let start = (items.length >> 1) - 1; start >= 0; start--) {
    siftDown(start, items.length)
  }
  for (let end = items.length - 1; end > 0; end--) {
    ;[items[0], items[end]] = [items[end], items[0]]
    siftDown(0, end)
  }
  return items
}

function countingSort(input) {
  const counts = []
  for (const value of input) {
    counts[value] = (counts[value] ?? 0) + 1
  }
  const result = []
  counts.forEach((count, value) => {
    for (let copy = 0; copy < count; copy++) {
      result.push(value)
    }
  })
  return result
}

function pseudoRandomNumbers(count, seed) {
  const numbers = []
  let state = seed
  for (let index = 0; index < count; index++) {
    state = (state * 75 + 74) % 65537
    numbers.push(state % 100)
  }
  return numbers
}

const algorithms = { bubbleSort, insertionSort, selectionSort, mergeSort, quickSort, heapSort, countingSort }
const inputs = [
  [5, 2, 9, 1, 5, 6],
  [],
  [1],
  [3, 3, 3],
  [9, 8, 7, 6, 5, 4, 3, 2, 1, 0],
  pseudoRandomNumbers(40, 42),
]
for (const input of inputs) {
  const expected = [...input].sort((first, second) => first - second).join(",")
  const results = Object.entries(algorithms).map(([name, sort]) => [name, sort(input).join(",") === expected])
  const failures = results.filter(([, matches]) => !matches).map(([name]) => name)
  console.log(`${input.length} items: ${failures.length === 0 ? "all agree" : "differ: " + failures.join(" ")}`)
}
console.log(mergeSort(pseudoRandomNumbers(15, 7)).join(" "))

const people = [
  { name: "Kai", age: 30 },
  { name: "Ann", age: 25 },
  { name: "Bo", age: 30 },
  { name: "Cy", age: 25 },
]
function stableInsertionSortBy(items, key) {
  const result = [...items]
  for (let index = 1; index < result.length; index++) {
    const current = result[index]
    let position = index - 1
    while (position >= 0 && result[position][key] > current[key]) {
      result[position + 1] = result[position]
      position--
    }
    result[position + 1] = current
  }
  return result
}
console.log("stable by age:", stableInsertionSortBy(people, "age").map(person => person.name).join(" "))
console.log("strings:", insertionSort(["pear", "Apple", "banana", "apple"]).join(" "))
