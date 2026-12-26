// TextDecoder's legacy encodings and its node details: single-byte encodings with fatal
// decoding, UTF-16BE streamed and flushed, labels lower-cased and trimmed, the state kept
// under symbols, inspection, and encodeInto stopping where node's best fit stops.

import { inspect } from "node:util";

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

const bytes = new Uint8Array([0x41, 0x80, 0xa4, 0xbf, 0xe9, 0xff]);
for (const label of ["windows-1252", "koi8-r", "iso-8859-2", "ibm866", "macintosh", "x-user-defined", "iso-8859-8-i"]) {
  const decoder = new TextDecoder(label);
  console.log(label, decoder.encoding, [...decoder.decode(bytes)].map((c) => c.codePointAt(0).toString(16)).join(" "));
}
attempt(() => new TextDecoder("iso-8859-3", { fatal: true }).decode(new Uint8Array([0xa5])));
attempt(() => new TextDecoder("iso-8859-8-i", { fatal: true }).decode(new Uint8Array([0xa1])));
console.log(JSON.stringify(new TextDecoder("iso-8859-3").decode(new Uint8Array([0x41, 0xa5]))));

const big = new TextDecoder("utf-16be");
console.log(JSON.stringify(big.decode(new Uint8Array([0xfe, 0xff, 0x00]), { stream: true })), big.decode(new Uint8Array([0x41, 0xd8, 0x3d, 0xde, 0x00])));
console.log(JSON.stringify(new TextDecoder("utf-16le").decode(new Uint8Array([0x00, 0xd8, 0x41]))));
attempt(() => new TextDecoder("utf-16be", { fatal: true }).decode(new Uint8Array([0xdc, 0x00])));
attempt(() => new TextDecoder("utf-16le").decode("x"));

for (const label of ["\u212Aoi8-r", " ISO-8859-1\n", "unicode", "dos-874", "\u000butf8", "replacement"]) {
  attempt(() => new TextDecoder(label).encoding);
}

const decoder = new TextDecoder("latin1", { fatal: true });
console.log(Object.getOwnPropertySymbols(decoder).map(String));
console.log(Object.getOwnPropertySymbols(new TextDecoder()).map(String));
console.log(inspect(decoder), inspect(new TextEncoder()), inspect([new TextEncoder()], { depth: 0 }));
console.log(inspect(new TextDecoder(), { showHidden: true }));
class Mine extends TextDecoder {}
console.log(inspect(new Mine("utf-16le")), Object.prototype.toString.call(new Mine()));
console.log(Object.create(new TextDecoder()).decode(new Uint8Array([0x68, 0x69])));
attempt(() => TextEncoder.prototype.encode.call({}));
attempt(() => Object.getOwnPropertyDescriptor(TextEncoder.prototype, "encoding").get.call({}));
attempt(() => new TextEncoder().encodeInto(1, new Uint8Array(1)));

const encoder = new TextEncoder();
const cyrillic = "a" + "\u0410".repeat(40);
console.log([5, 9, 41, 67, 79, 81].map((size) => Object.values(encoder.encodeInto(cyrillic, new Uint8Array(size))).join("/")).join(" "));
console.log(encoder.encodeInto("\ud83d\ude00".repeat(20), new Uint8Array(10)), encoder.encodeInto("a\ud800", new Uint8Array(3)));
