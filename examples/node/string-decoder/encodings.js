//
// node:string_decoder in each encoding node knows: UTF-16 with split code units and
// surrogate pairs, base64 and base64url in groups of three bytes, and the single-byte
// encodings, which never hold anything back. Then the errors node throws.
//

import { StringDecoder } from "node:string_decoder"

function chunked(encoding, bytes, size) {
  const decoder = new StringDecoder(encoding)
  const out = []
  for (let i = 0; i < bytes.length; i += size) {
    out.push(decoder.write(bytes.subarray(i, i + size)))
  }
  out.push(decoder.end())
  return out
}

const ucs2 = Buffer.from("h😀é!", "utf16le")
for (const size of [1, 2, 3, 5]) console.log("utf16le", size, JSON.stringify(chunked("utf16le", ucs2, size)))
console.log("odd byte", JSON.stringify(chunked("ucs2", Buffer.from([0x61, 0x00, 0x62]), 2)))
console.log("lone high", JSON.stringify(chunked("utf-16le", Buffer.from([0x3d, 0xd8]), 2)))

const data = Buffer.from("any carnal pleasure.")
for (const encoding of ["base64", "base64url", "hex", "latin1", "binary", "ascii"]) {
  for (const size of [1, 2, 4]) console.log(encoding, size, JSON.stringify(chunked(encoding, data, size).join("")))
}
console.log(JSON.stringify(chunked("latin1", Buffer.from([0xe9, 0xff, 0x41]), 1)))

const legacy = new StringDecoder("utf8")
legacy.write(Buffer.from([0xe2]))
console.log(JSON.stringify(legacy.text(Buffer.from("xx€"), 2)), legacy.lastNeed)

for (const make of [
  () => new StringDecoder("utf-9"),
  () => new StringDecoder("utf8").write(42),
  () => StringDecoder.prototype.write.call({}, Buffer.from("x")),
]) {
  try {
    make()
  } catch (error) {
    console.log(error.name, error.code, error.message)
  }
}
