//
// A CommonJS TypeScript module, which runs once whatever type it is imported with.
//

console.log("shared.cts runs")

const shared: { name: string } = { name: "shared" }
module.exports = shared
