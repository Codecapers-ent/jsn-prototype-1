// TextEncoder, TextDecoder, atob and btoa: UTF-8 with lone surrogates and ill-formed bytes,
// encodeInto, a streamed decode, UTF-16LE and windows-1252, byte order marks, fatal decoding,
// forgiving base64 and the errors for wrong arguments.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

const encoder = new TextEncoder();
console.log(encoder.encoding, encoder.encode("héllo €"), encoder.encodeInto("héllo", new Uint8Array(3)));
console.log(encoder.encode("\ud800x"), encoder.encode(), encoder.encode("😀"));
const decoder = new TextDecoder();
console.log(decoder.encoding, decoder.fatal, decoder.ignoreBOM);
console.log(decoder.decode(new Uint8Array([0xef, 0xbb, 0xbf, 0x68, 0xff, 0x69])), JSON.stringify(decoder.decode()));
console.log(decoder.decode(new Uint8Array([0xe2, 0x28, 0xa1, 0xf0, 0x9f, 0x98, 0x80, 0xed, 0xa0, 0x80])));
console.log(new TextDecoder("utf-8", { ignoreBOM: true }).decode(new Uint8Array([0xef, 0xbb, 0xbf, 0x68])).length);
console.log(new TextDecoder("utf-16le").decode(new Uint8Array([0x68, 0, 0x69, 0])));
console.log(new TextDecoder("latin1").encoding, new TextDecoder("ascii").encoding, new TextDecoder(" UTF8 ").encoding);
attempt(() => new TextDecoder("nope"));
attempt(() => new TextDecoder("utf-8", { fatal: true }).decode(new Uint8Array([0xff])));
attempt(() => new TextDecoder().decode("abc"));
console.log(JSON.stringify(new TextDecoder().decode(new ArrayBuffer(2))));
console.log(new TextDecoder().decode(new DataView(new Uint8Array([0x61, 0x62]).buffer)));
const streaming = new TextDecoder();
console.log(JSON.stringify(streaming.decode(new Uint8Array([0xe2, 0x82]), { stream: true })), streaming.decode(new Uint8Array([0xac])));
console.log(new TextDecoder("utf-16le").decode(new Uint8Array([0xff, 0xfe, 0x68, 0])));
console.log(new TextDecoder("windows-1252").decode(new Uint8Array([0x80, 0xe9])), new TextDecoder("latin1").decode(new Uint8Array([0x80])));

attempt(() => btoa());
attempt(() => btoa("€"));
attempt(() => atob("a"));
attempt(() => atob(" aGV sbG8= "));
attempt(() => atob("aGVsbG8"));
attempt(() => btoa(null));
attempt(() => atob(undefined));
attempt(() => atob("ab=c"));
console.log(btoa(""), btoa("a"), btoa("ab"), btoa("abc"), btoa("\xff\xfe"), atob("//4="));
console.log(Object.keys(TextEncoder.prototype), Object.keys(TextDecoder.prototype));
