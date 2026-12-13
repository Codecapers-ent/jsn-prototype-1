// Prints two lines, then throws an error that no catch handles, so the program exits with code 1.
function checkInventory(items) {
  console.log("checking", items.length, "items")
  for (const item of items) {
    if (item.count < 0) {
      throw new RangeError(`negative count for ${item.name}`)
    }
    console.log(item.name, "ok")
  }
}

checkInventory([
  { name: "bolts", count: 3 },
  { name: "nuts", count: -1 },
  { name: "washers", count: 9 },
])
console.log("never printed")
