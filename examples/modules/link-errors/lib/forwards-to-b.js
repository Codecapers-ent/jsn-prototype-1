//
// Re-exports circularName from forwards-to-a.js, which re-exports it from this module, so the name
// never resolves to a binding. It prints a line when it runs, which it never does.
//

console.log("forwards-to-b.js runs")

export { circularName } from "./forwards-to-a.js"
