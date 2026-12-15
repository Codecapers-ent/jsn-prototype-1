// Behaviour: process.hrtime.bigint, process.uptime and process.memoryUsage
//
// The clocks move forward, and memory use is reported in bytes.
//

const start = process.hrtime.bigint()
await new Promise(resolve => setTimeout(resolve, 2))
console.log(process.hrtime.bigint() > start, process.uptime() > 0)
const memory = process.memoryUsage()
console.log(typeof memory.rss, memory.heapUsed > 0)
