//
// The process's facts, clocks and memory use, printed as what stays the same on every system:
// their types, and that the clocks only go forward.
//

import processModule, { nextTick, platform, hrtime } from "node:process"

console.log(processModule === process, nextTick === process.nextTick, platform === process.platform)
console.log(Object.prototype.toString.call(process), typeof process.on, typeof process.emit)
console.log(["linux", "darwin", "win32"].includes(process.platform), ["x64", "arm64"].includes(process.arch))
console.log(/^v\d+\.\d+\.\d+$/.test(process.version), process.version === `v${process.versions.node}`)
console.log(typeof process.pid, process.pid > 0, typeof process.title, process.release.name, process.execArgv)
console.log(typeof process.cwd(), typeof process.features.inspector)

const [seconds, nanoseconds] = hrtime()
console.log(Number.isInteger(seconds), nanoseconds >= 0 && nanoseconds < 1e9)
const start = process.hrtime()
const startBig = process.hrtime.bigint()
const until = Date.now() + 3
while (Date.now() < until) {}
const [ds, dn] = process.hrtime(start)
console.log(ds * 1e9 + dn > 0, typeof startBig, process.hrtime.bigint() > startBig, process.uptime() > 0)
try {
  process.hrtime([1])
} catch (error) {
  console.log(error.code)
}

const memory = process.memoryUsage()
console.log(Object.keys(memory).join(), memory.heapUsed > 0, memory.heapUsed <= memory.heapTotal, process.memoryUsage.rss() > 0)
