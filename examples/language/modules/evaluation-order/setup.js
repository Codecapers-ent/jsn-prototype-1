// Runs once for its side effect, however many modules import it.
console.log("setup.js runs")
globalThis.setupCount = (globalThis.setupCount ?? 0) + 1
