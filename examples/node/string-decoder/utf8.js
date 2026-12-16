//
// node:string_decoder with UTF-8: characters split across chunks at every byte, a chunk that
// ends a character early, bytes that never finish one, and what end() gives back.
//

import { StringDecoder } from "node:string_decoder"

const text = "a€b😀c¢"
const bytes = Buffer.from(text)

// Each byte on its own: the decoder gives a character only once all of its bytes are in.
const decoder = new StringDecoder("utf8")
const parts = []
for (let i = 0; i < bytes.length; i++) {
  parts.push(decoder.write(bytes.subarray(i, i + 1)))
  console.log(i, JSON.stringify(parts[i]), decoder.lastNeed, decoder.lastTotal, [...decoder.lastChar])
}
console.log(parts.join("") === text, JSON.stringify(decoder.end()))

// Every place to split the bytes in two gives the text back.
for (let split = 0; split <= bytes.length; split++) {
  const d = new StringDecoder()
  const out = d.write(bytes.subarray(0, split)) + d.end(bytes.subarray(split))
  if (out !== text) console.log("split", split, JSON.stringify(out))
}

// A character cut short by a byte that does not continue it, and one never finished.
const broken = new StringDecoder("utf-8")
console.log(JSON.stringify(broken.write(Buffer.from([0xe2, 0x82]))))
console.log(JSON.stringify(broken.write(Buffer.from([0x41, 0xf0, 0x9f]))))
console.log(JSON.stringify(broken.end()))
console.log(JSON.stringify(broken.end(Buffer.from([0x80, 0x80, 0x80, 0x80, 0xff]))))

// Strings pass through, and other views read their bytes.
const views = new StringDecoder("utf8")
console.log(views.write("as is"), views.write(new Uint16Array([0x6968])), views.write(new DataView(Buffer.from("ok").buffer, 0, 0)))
console.log(views.encoding, new StringDecoder().encoding, new StringDecoder("UTF8").encoding)
