// Sorts with comparison functions: numbers, strings without locale rules, and several keys.
const numbers = [10, 9, 1, 100, 25, -3]
console.log("default sort compares strings:", [...numbers].sort().join(" "))
console.log("numeric:", [...numbers].sort((first, second) => first - second).join(" "))
console.log("descending:", [...numbers].sort((first, second) => second - first).join(" "))

function compareText(first, second) {
  if (first < second) {
    return -1
  }
  return first > second ? 1 : 0
}
const names = ["bob", "Alice", "carol", "alice", "Bob"]
console.log("by code unit:", [...names].sort(compareText).join(" "))
console.log("ignoring case:", [...names].sort((first, second) => compareText(first.toLowerCase(), second.toLowerCase()) || compareText(first, second)).join(" "))

const tasks = [
  { title: "write", priority: 2, done: false },
  { title: "test", priority: 1, done: true },
  { title: "plan", priority: 1, done: false },
  { title: "ship", priority: 3, done: false },
]
const ordered = [...tasks].sort((first, second) => Number(first.done) - Number(second.done) || first.priority - second.priority || compareText(first.title, second.title))
console.log(ordered.map(task => `${task.title}(${task.priority}${task.done ? ", done" : ""})`).join(" "))

const mixed = [3, "2", 1, "10"]
console.log("mixed values compared as numbers:", [...mixed].sort((first, second) => first - second).join(" "))
console.log("max by comparison:", tasks.reduce((best, task) => (task.priority > best.priority ? task : best)).title)
