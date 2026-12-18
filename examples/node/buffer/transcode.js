// buffer.transcode: re-encodes bytes between ASCII, Latin-1, UTF-8 and UTF-16LE as node does,
// with "?" for a character the target cannot hold and errors for what it cannot read.
import buffer, { transcode, Buffer } from "node:buffer";

const encodings = ["ascii", "latin1", "utf8", "ucs2"];
const inputs = {
  ascii: [Buffer.from([0x41, 0x80, 0xff, 0x7f])],
  latin1: [Buffer.from([0x41, 0xe9, 0xff, 0x80])],
  utf8: [Buffer.from("aé€😀"), Buffer.from([0x41, 0xc3]), Buffer.from([0x41, 0xff, 0x42]), Buffer.from([0xed, 0xa0, 0x80]), Buffer.from([0xc0, 0x80])],
  ucs2: [Buffer.from("aé€😀", "ucs2"), Buffer.from([0x41, 0, 0x00, 0xd8, 0x42, 0]), Buffer.from([0x41, 0, 0x42]), Buffer.from([0x00, 0xdc, 0x41, 0]), Buffer.from([0x41])],
};
for (const from of encodings) {
  for (const input of inputs[from]) {
    const results = encodings.map((to) => {
      try {
        return transcode(input, from, to).toString("hex");
      } catch (error) {
        return `${error.code}/${error.errno}`;
      }
    });
    console.log(from, input.toString("hex"), results.join(" "));
  }
}

const made = transcode(new Uint8Array([0x68, 0xc3, 0xa9]), "UTF-8", "binary");
console.log(Buffer.isBuffer(made), made, transcode(Buffer.from("hi"), undefined, "utf16le"), transcode(Buffer.alloc(0), "nope", "nope").length);
console.log(buffer.transcode === transcode, transcode.name, transcode.length);
for (const [source, from, to] of [[Buffer.from("a"), "hex", "utf8"], [Buffer.from("a"), "utf8", "base64"], ["text", "utf8", "ucs2"]]) {
  try {
    transcode(source, from, to);
  } catch (error) {
    console.log(error.name, error.code, error.errno, error.message, Object.keys(error));
  }
}
