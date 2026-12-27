// Behaviour: Bun.ArrayBufferSink, concatArrayBuffers and allocUnsafe
//
// Builds buffers from parts.
//

const sink = new Bun.ArrayBufferSink()
sink.start({ asUint8Array: true, stream: true })
sink.write("ab")
sink.write(new Uint8Array([99]))
console.log(sink.flush().join())
sink.write("d")
console.log(sink.end().join())
const first = new Uint8Array([1, 2])
const second = new Uint8Array([3])
console.log(new Uint8Array(Bun.concatArrayBuffers([first, second.buffer])).join())
console.log(Bun.concatArrayBuffers([first, second], 2, true).join(), Bun.allocUnsafe(4).length)
