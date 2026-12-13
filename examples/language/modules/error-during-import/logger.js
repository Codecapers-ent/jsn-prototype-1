// Runs before failing.js because main.js imports it first.
console.log("logger.js runs")
export function log(message) {
  console.log(message)
}
