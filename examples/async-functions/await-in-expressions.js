//
// Puts await in many places inside expressions: operands, arguments, template literals,
// conditions, array and object literals, computed keys, destructuring defaults, optional chains
// and logical assignment. Operands still run left to right, and each await pauses only the
// function it is in.
//

const log = []

//
// Records the name and returns the value after a microtask.
//
async function value(name, result) {
  log.push(name)
  await null
  return result
}

//
// Evaluates the awaits in each kind of expression and prints the results.
//
async function main() {
  console.log("sum:", (await value("left", 2)) + (await value("right", 3)))
  console.log("order of the operands:", log.splice(0).join(" "))

  console.log("arguments:", Math.max(await value("a", 4), 9, await value("b", 6)))
  console.log("template:", `${await value("t", "hello")} ${await value("u", "world")}`)
  console.log("condition:", (await value("test", false)) ? "yes" : await value("no", "no"))
  console.log("array:", [await value("x", 1), 2, await value("y", 3)].join(","))

  const key = "dynamic"
  const record = {
    [await value("key", key)]: await value("val", "computed"),
    plain: await value("plain", "plain"),
  }
  console.log("object:", JSON.stringify(record))

  const { size = await value("default", "medium"), color } = { color: "red" }
  console.log("destructuring default:", size, color)

  const maybe = await value("maybe", { inner: { depth: 2 } })
  console.log("optional chain:", maybe?.inner?.depth, (await value("none", null))?.inner)

  let cached = null
  cached ??= await value("fill", "filled")
  cached ??= await value("skip", "not used")
  console.log("logical assignment:", cached)

  console.log("typeof await:", typeof (await value("type", 1n)))
  console.log("await of await:", await await value("double", "twice"))
  console.log("comma:", (await value("first", 1), await value("second", 2)))
  console.log("in a loop condition:", await (async () => {
    let count = 0
    while (await value("condition", count < 3)) {
      count += 1
    }
    return count
  })())
  console.log("order of the rest:", log.splice(0).join(" "))
}

main()
