//
// process.stdin with no input, as the smoke tests run it: a data listener starts
// the flow, the end of the input emits 'end', and its facts are node's.
//

console.log(process.stdin.fd, process.stdin.readable, process.stdin.readableFlowing)
console.log(process.stdin.isPaused(), process.stdin.destroyed, typeof process.stdin.on)
console.log(process.openStdin() === process.stdin)
process.stdin.setEncoding("utf8")
process.stdin.on("data", (chunk) => console.log("data", chunk.length))
process.stdin.on("end", () => {
  console.log("end", process.stdin.readable, process.stdin.readableEnded)
})
