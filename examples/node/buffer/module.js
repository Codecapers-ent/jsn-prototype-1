// The node:buffer module beside Buffer: its checks, limits, atob and btoa, and what require gives.
import buffer, { Buffer, isUtf8, isAscii, isLatin1, atob, btoa, constants, kStringMaxLength } from "node:buffer";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
console.log(Buffer === globalThis.Buffer, require("buffer") === buffer, require("node:buffer").Buffer === Buffer);
console.log(isUtf8(Buffer.from("é")), isUtf8(new Uint8Array([0xc3])), isAscii(Buffer.from("abc")), isAscii(new ArrayBuffer(2)), isLatin1("é"), isLatin1("ā"));
console.log(atob === globalThis.atob, btoa("hi"), atob("aGk="), constants.MAX_STRING_LENGTH === kStringMaxLength, buffer.INSPECT_MAX_BYTES);
buffer.INSPECT_MAX_BYTES = 2;
console.log(Buffer.from("abcd"));
console.log(Buffer.stringLength(Buffer.from("héllo")), Buffer.stringLength(Buffer.from("abc"), "base64"));
try {
  isUtf8("text");
} catch (error) {
  console.log(error.code, error.message);
}
