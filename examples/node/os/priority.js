//
// getPriority and setPriority from node:os, on this process alone: its priority read three
// ways, set to the value it already holds, and the errors a bad pid or priority throws, with
// node's codes and messages. A pid no process holds gives a system error, whose message
// belongs to the operating system, so only its name and code are printed.
//

import os from "node:os"

const own = os.getPriority()
console.log(Number.isInteger(own), own >= -20 && own <= 19)
console.log(own === os.getPriority(0), own === os.getPriority(process.pid))
console.log(os.setPriority(own), os.setPriority(0, own), os.getPriority() === own)

const priority = os.constants.priority
console.log(priority.PRIORITY_LOW > priority.PRIORITY_BELOW_NORMAL, priority.PRIORITY_BELOW_NORMAL > priority.PRIORITY_NORMAL)
console.log(priority.PRIORITY_NORMAL > priority.PRIORITY_ABOVE_NORMAL, priority.PRIORITY_ABOVE_NORMAL > priority.PRIORITY_HIGH)
console.log(priority.PRIORITY_HIGH > priority.PRIORITY_HIGHEST)

function show(label, run) {
  try {
    run()
    console.log(label, "no error")
  } catch (error) {
    console.log(label, error.name, error.code, error.message)
  }
}

show("getPriority string", () => os.getPriority("x"))
show("getPriority null", () => os.getPriority(null))
show("getPriority fraction", () => os.getPriority(1.5))
show("getPriority NaN", () => os.getPriority(NaN))
show("getPriority too large", () => os.getPriority(2147483648))
show("setPriority string priority", () => os.setPriority(0, "x"))
show("setPriority null priority", () => os.setPriority(0, null))
show("setPriority fraction", () => os.setPriority(0, 1.5))
show("setPriority too high", () => os.setPriority(0, 20))
show("setPriority too low", () => os.setPriority(0, -21))
show("setPriority string pid", () => os.setPriority("x", 0))
show("setPriority fraction pid", () => os.setPriority(1.5, 0))
show("setPriority no arguments", () => os.setPriority())

function showSystemError(label, run) {
  try {
    run()
    console.log(label, "no error")
  } catch (error) {
    console.log(label, error.name, error.code)
  }
}

showSystemError("getPriority missing process", () => os.getPriority(2147483647))
showSystemError("setPriority missing process", () => os.setPriority(2147483647, own))
console.log(os.getPriority() === own)
