//
// Uint8Array to and from base64 and hex: toBase64 with either alphabet and without padding,
// toHex, the static fromBase64 and fromHex, and setFromBase64 and setFromHex, which fill an
// existing array and say how much they read and wrote. Bad input is a SyntaxError.
//

const bytes = new Uint8Array([72, 105, 33, 250, 251, 255])
console.log(bytes.toBase64(), bytes.toBase64({ alphabet: "base64url" }), bytes.toHex())
console.log(bytes.subarray(0, 4).toBase64(), bytes.subarray(0, 4).toBase64({ omitPadding: true }))

console.log(Array.from(Uint8Array.fromBase64("SGkh+vv/")), Array.from(Uint8Array.fromHex("4869")))
console.log(Array.from(Uint8Array.fromBase64(" SG k= \n")))

for (const lastChunkHandling of ["loose", "strict", "stop-before-partial"]) {
  try {
    console.log(lastChunkHandling, Array.from(Uint8Array.fromBase64("SGkhSG", { lastChunkHandling })))
  } catch (error) {
    console.log(lastChunkHandling, `${error.name}: ${error.message}`)
  }
}

const target = new Uint8Array(4)
console.log(target.setFromBase64("SGkhSGkh"), Array.from(target))
console.log(target.setFromHex("cafe"), Array.from(target))

for (const bad of [() => Uint8Array.fromBase64("SG!h"), () => Uint8Array.fromHex("abc"), () => Uint8Array.fromBase64(42)]) {
  try {
    bad()
  } catch (error) {
    console.log(`${error.name}: ${error.message}`)
  }
}
