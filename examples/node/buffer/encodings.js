// Buffer turns strings into bytes and back in each of node's encodings, and shows itself as
// <Buffer ...> in console.log.
const text = "héllo wörld 😀";
for (const encoding of ["utf8", "utf16le", "latin1", "ascii", "base64", "base64url", "hex"]) {
  const bytes = Buffer.from(text, encoding);
  console.log(encoding, bytes.length, Buffer.byteLength(text, encoding), bytes.toString(encoding));
}
console.log(Buffer.from(text));
console.log(Buffer.from("aGVsbG8gd29y bGQ=\n", "base64").toString(), Buffer.from("_-8", "base64url"));
console.log(Buffer.from("abzz12", "hex"), Buffer.from([0xed, 0xa0, 0x80, 0x61, 0xc3]).toString());
console.log(Buffer.from("\ud800x"), Buffer.from("abc").toString("ucs2"), Buffer.isEncoding("UTF-16LE"), Buffer.isEncoding("utf32"));
const big = Buffer.alloc(60, "ab");
big.label = "sixty";
console.log(big);
console.log(JSON.stringify(Buffer.from("hi")), Buffer.from("hi").toJSON());
try {
  Buffer.from("x", "utf32");
} catch (error) {
  console.log(error.name, error.code, error.message);
}
