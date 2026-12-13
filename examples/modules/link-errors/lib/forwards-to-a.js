//
// Re-exports circularName from forwards-to-b.js, which re-exports it from this module, so the name
// never resolves to a binding. It prints a line when it runs, which it never does.
//

console.log("forwards-to-a.js runs")

export { circularName } from "./forwards-to-b.js"
