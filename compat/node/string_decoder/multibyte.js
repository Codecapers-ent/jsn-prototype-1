// Behaviour: StringDecoder
//
// Decodes a multi-byte character split across two buffers.
//

import { StringDecoder } from "node:string_decoder"

const decoder = new StringDecoder("utf8")
const euro = Buffer.from("€")
console.log(JSON.stringify(decoder.write(euro.subarray(0, 1))))
console.log(decoder.write(euro.subarray(1)), JSON.stringify(decoder.end()))
