// Web readable streams: a pull source, tee, values iteration and
// ReadableStream.from.

const lines = []
let count = 0
const source = new ReadableStream({
  pull(controller) {
    count += 1
    if (count <= 3) {
      controller.enqueue("chunk" + count)
    } else {
      controller.close()
    }
  },
})
const [first, second] = source.tee()
for await (const chunk of first) {
  lines.push("first " + chunk)
}
const reader = second.getReader()
while (true) {
  const { value, done } = await reader.read()
  if (done) {
    break
  }
  lines.push("second " + value)
}
lines.push("locked " + second.locked)
reader.releaseLock()
lines.push("locked " + second.locked)

for await (const value of ReadableStream.from(["a", "b"])) {
  lines.push("from " + value)
}

const cancelled = new ReadableStream({
  start(controller) {
    controller.enqueue("x")
  },
  cancel(reason) {
    lines.push("cancelled " + reason)
  },
})
await cancelled.cancel("no longer needed")
console.log(lines.join("\n"))
