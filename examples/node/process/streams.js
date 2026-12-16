//
// process.stdout and process.stderr: write takes strings, strings in other encodings and
// bytes, without a line break of its own, and calls its callback on the next tick.
//

process.stdout.write("one, ")
process.stdout.write("two\n", () => console.log("written"))
process.stdout.write(Buffer.from("bytes\n"))
process.stdout.write("68690a", "hex")
process.stdout.write(new Uint8Array([0x6f, 0x6b, 0x0a]))
process.stderr.write("to standard error\n")
console.log(process.stdout.fd, process.stderr.fd, typeof process.stdout.on)
try {
  process.stdout.write(42)
} catch (error) {
  console.log(error.code)
}
