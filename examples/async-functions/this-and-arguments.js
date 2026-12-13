//
// Shows what this and arguments are inside async functions: an async function called as a method
// gets the object as this, an async arrow takes this and arguments from the function around it,
// and both keep them across awaits. call, apply and bind work on async functions as on any other.
//

//
// Returns this and the arguments as text, after a microtask.
//
async function describeCall() {
  await null
  const self = this === undefined ? "undefined" : this.name
  return `this is ${self}, arguments are ${Array.from(arguments).join(",")}`
}

const robot = {
  name: "robot",
  describeCall,
  //
  // Starts tasks that report this through an async arrow, after waits of their own.
  //
  async runTasks() {
    const report = async (task) => {
      await null
      return `${this.name} ran ${task} with ${arguments.length} arguments`
    }
    return Promise.all(["sweep", "dust"].map(report))
  },
  //
  // Passes an async function expression as a callback, so this inside it is undefined.
  //
  async lostThis() {
    const results = await Promise.all([1].map(async function () {
      await null
      return this === undefined
    }))
    return results[0]
  },
}

//
// Calls each form and prints this and arguments.
//
async function main() {
  console.log("plain call:", await describeCall(1, 2))
  console.log("method call:", await robot.describeCall("a"))
  console.log("call:", await describeCall.call({ name: "called" }, "x", "y"))
  console.log("apply:", await describeCall.apply({ name: "applied" }, [3, 4, 5]))
  const bound = describeCall.bind({ name: "bound" }, "first")
  console.log("bind:", await bound("second"))
  console.log("bound name:", bound.name)
  for (const line of await robot.runTasks("extra", "args")) {
    console.log("arrow:", line)
  }
  console.log("async function expression callback has undefined this:", await robot.lostThis())

  const arrow = async () => typeof this
  console.log("this of a top-level async arrow in a module:", await arrow())
}

main()
