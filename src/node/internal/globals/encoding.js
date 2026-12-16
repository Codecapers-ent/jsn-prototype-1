// node:internal/globals/encoding: the TextEncoder, TextDecoder, atob and btoa globals, as node
// gives them. TextDecoder reads UTF-8, UTF-16LE and windows-1252, which node also gives under
// the names latin1, ascii and iso-8859-1; docs/scope.md lists the encodings it leaves out. The
// runtime runs this module before the program's entry module when the program names one of
// them, as docs/node-modules.md explains.

import { DOMException } from "node:internal/globals/dom-exception";
import {
  ERR_ENCODING_INVALID_ENCODED_DATA,
  ERR_ENCODING_NOT_SUPPORTED,
  ERR_INVALID_ARG_TYPE,
  ERR_INVALID_THIS,
  ERR_MISSING_ARGS,
} from "node:internal/errors";

// Writes the UTF-8 of the code point at `index` of `text` into `bytes` at `offset`, a lone
// surrogate as U+FFFD, and returns how many UTF-16 units it read and bytes it wrote, or null
// when it does not fit in `limit`.
function encodeCodePoint(text, index, bytes, offset, limit) {
  let point = text.charCodeAt(index);
  let units = 1;
  if (point >= 0xd800 && point <= 0xdbff && index + 1 < text.length) {
    const next = text.charCodeAt(index + 1);
    if (next >= 0xdc00 && next <= 0xdfff) {
      point = 0x10000 + ((point - 0xd800) << 10) + (next - 0xdc00);
      units = 2;
    }
  }
  if (point >= 0xd800 && point <= 0xdfff) {
    point = 0xfffd;
  }
  const size = point < 0x80 ? 1 : point < 0x800 ? 2 : point < 0x10000 ? 3 : 4;
  if (offset + size > limit) {
    return null;
  }
  if (size === 1) {
    bytes[offset] = point;
  } else if (size === 2) {
    bytes[offset] = 0xc0 | (point >> 6);
    bytes[offset + 1] = 0x80 | (point & 0x3f);
  } else if (size === 3) {
    bytes[offset] = 0xe0 | (point >> 12);
    bytes[offset + 1] = 0x80 | ((point >> 6) & 0x3f);
    bytes[offset + 2] = 0x80 | (point & 0x3f);
  } else {
    bytes[offset] = 0xf0 | (point >> 18);
    bytes[offset + 1] = 0x80 | ((point >> 12) & 0x3f);
    bytes[offset + 2] = 0x80 | ((point >> 6) & 0x3f);
    bytes[offset + 3] = 0x80 | (point & 0x3f);
  }
  return { units, size };
}

const encoders = new WeakSet();

export class TextEncoder {
  constructor() {
    encoders.add(this);
  }

  get encoding() {
    checkEncoder(this);
    return "utf-8";
  }

  encode(input = "") {
    checkEncoder(this);
    const text = `${input}`;
    const bytes = new Uint8Array(text.length * 3);
    let index = 0;
    let offset = 0;
    while (index < text.length) {
      const step = encodeCodePoint(text, index, bytes, offset, bytes.length);
      index += step.units;
      offset += step.size;
    }
    return bytes.slice(0, offset);
  }

  encodeInto(source, destination) {
    checkEncoder(this);
    if (!(destination instanceof Uint8Array)) {
      throw new ERR_INVALID_ARG_TYPE("dest", "Uint8Array", destination);
    }
    const text = `${source}`;
    let read = 0;
    let written = 0;
    while (read < text.length) {
      const step = encodeCodePoint(text, read, destination, written, destination.length);
      if (step === null) {
        break;
      }
      read += step.units;
      written += step.size;
    }
    return { read, written };
  }
}

function checkEncoder(object) {
  if (!encoders.has(object)) {
    throw new ERR_INVALID_THIS("TextEncoder");
  }
}

defineTag(TextEncoder, "TextEncoder");

// The labels of each encoding TextDecoder reads, as the WHATWG Encoding Standard names them.
const labels = new Map();
for (const label of ["unicode-1-1-utf-8", "unicode11utf8", "unicode20utf8", "utf-8", "utf8", "x-unicode20utf8"]) {
  labels.set(label, "utf-8");
}
for (const label of ["csunicode", "iso-10646-ucs-2", "ucs-2", "unicode", "unicodefeff", "utf-16", "utf-16le"]) {
  labels.set(label, "utf-16le");
}
for (const label of [
  "ansi_x3.4-1968", "ascii", "cp1252", "cp819", "csisolatin1", "ibm819", "iso-8859-1", "iso-ir-100",
  "iso8859-1", "iso88591", "iso_8859-1", "iso_8859-1:1987", "l1", "latin1", "us-ascii", "windows-1252",
  "x-cp1252",
]) {
  labels.set(label, "windows-1252");
}

// The characters windows-1252 gives bytes 0x80 to 0x9f, which latin1 leaves as controls.
const windows1252High = [
  0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021, 0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f,
  0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, 0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178,
];

// The state of each TextDecoder: its encoding, flags, and the bytes of a character a streamed
// decode has not finished yet.
const decoders = new WeakMap();

function decoderOf(object) {
  const state = decoders.get(object);
  if (state === undefined) {
    throw new ERR_INVALID_THIS("TextDecoder");
  }
  return state;
}

// Returns the bytes of `input`, an ArrayBuffer, a SharedArrayBuffer or a view of one.
function bytesOf(input) {
  if (ArrayBuffer.isView(input)) {
    return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
  }
  if (input instanceof ArrayBuffer || (typeof SharedArrayBuffer === "function" && input instanceof SharedArrayBuffer)) {
    return new Uint8Array(input);
  }
  const error = new ERR_INVALID_ARG_TYPE("list", ["SharedArrayBuffer", "ArrayBuffer", "ArrayBufferView"], input);
  error.message = `The "list" argument must be an instance of SharedArrayBuffer, ArrayBuffer or ArrayBufferView.`;
  throw error;
}

// Joins the code points in `points` into a string, in pieces small enough to pass as arguments.
function stringOf(points) {
  let text = "";
  for (let start = 0; start < points.length; start += 8192) {
    text += String.fromCodePoint(...points.slice(start, start + 8192));
  }
  return text;
}

// Decodes UTF-8 `bytes` into code points, each ill-formed sequence as U+FFFD as the Encoding
// Standard says, and returns them with how many bytes at the end start a character that more
// bytes may finish, when `stream` is set. Throws for an ill-formed sequence when `fatal` is set.
function decodeUtf8(bytes, stream, fatal) {
  const points = [];
  let index = 0;
  while (index < bytes.length) {
    const lead = bytes[index];
    if (lead < 0x80) {
      points.push(lead);
      index += 1;
      continue;
    }
    let needed = 0;
    let point = 0;
    let lower = 0x80;
    let upper = 0xbf;
    if (lead >= 0xc2 && lead <= 0xdf) {
      needed = 1;
      point = lead & 0x1f;
    } else if (lead >= 0xe0 && lead <= 0xef) {
      needed = 2;
      point = lead & 0x0f;
      lower = lead === 0xe0 ? 0xa0 : 0x80;
      upper = lead === 0xed ? 0x9f : 0xbf;
    } else if (lead >= 0xf0 && lead <= 0xf4) {
      needed = 3;
      point = lead & 0x07;
      lower = lead === 0xf0 ? 0x90 : 0x80;
      upper = lead === 0xf4 ? 0x8f : 0xbf;
    } else {
      if (fatal) {
        throw new ERR_ENCODING_INVALID_ENCODED_DATA("utf-8");
      }
      points.push(0xfffd);
      index += 1;
      continue;
    }
    let seen = 0;
    let valid = true;
    while (seen < needed) {
      const at = index + 1 + seen;
      if (at >= bytes.length) {
        if (stream) {
          return { points, pending: bytes.length - index };
        }
        valid = false;
        break;
      }
      const byte = bytes[at];
      if (byte < lower || byte > upper) {
        valid = false;
        break;
      }
      lower = 0x80;
      upper = 0xbf;
      point = (point << 6) | (byte & 0x3f);
      seen += 1;
    }
    if (!valid) {
      if (fatal) {
        throw new ERR_ENCODING_INVALID_ENCODED_DATA("utf-8");
      }
      points.push(0xfffd);
      index += 1 + seen;
      continue;
    }
    points.push(point);
    index += 1 + needed;
  }
  return { points, pending: 0 };
}

// Decodes UTF-16LE `bytes` into code points, a lone surrogate as U+FFFD, keeping an odd byte or
// a high surrogate at the end for more bytes when `stream` is set.
function decodeUtf16(bytes, stream, fatal) {
  const points = [];
  let index = 0;
  while (index + 1 < bytes.length) {
    const unit = bytes[index] | (bytes[index + 1] << 8);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (index + 3 < bytes.length) {
        const next = bytes[index + 2] | (bytes[index + 3] << 8);
        if (next >= 0xdc00 && next <= 0xdfff) {
          points.push(0x10000 + ((unit - 0xd800) << 10) + (next - 0xdc00));
          index += 4;
          continue;
        }
      } else if (stream) {
        return { points, pending: bytes.length - index };
      }
    }
    if (unit >= 0xd800 && unit <= 0xdfff) {
      if (fatal) {
        throw new ERR_ENCODING_INVALID_ENCODED_DATA("utf-16le");
      }
      points.push(0xfffd);
    } else {
      points.push(unit);
    }
    index += 2;
  }
  if (index < bytes.length) {
    if (stream) {
      return { points, pending: bytes.length - index };
    }
    if (fatal) {
      throw new ERR_ENCODING_INVALID_ENCODED_DATA("utf-16le");
    }
    points.push(0xfffd);
  }
  return { points, pending: 0 };
}

export class TextDecoder {
  constructor(label = "utf-8", options = undefined) {
    const name = `${label}`.trim().toLowerCase();
    const encoding = labels.get(name);
    if (encoding === undefined) {
      throw new ERR_ENCODING_NOT_SUPPORTED(`${label}`);
    }
    if (options !== undefined && options !== null && typeof options !== "object") {
      throw new ERR_INVALID_ARG_TYPE("options", "object", options);
    }
    decoders.set(this, {
      encoding,
      fatal: Boolean(options?.fatal),
      ignoreBOM: Boolean(options?.ignoreBOM),
      pending: new Uint8Array(0),
      bomSeen: false,
    });
  }

  decode(input = undefined, options = undefined) {
    const state = decoderOf(this);
    const stream = Boolean(options?.stream);
    let bytes = input === undefined ? new Uint8Array(0) : bytesOf(input);
    if (state.pending.length > 0) {
      const joined = new Uint8Array(state.pending.length + bytes.length);
      joined.set(state.pending);
      joined.set(bytes, state.pending.length);
      bytes = joined;
    }
    let points;
    let pending = 0;
    if (state.encoding === "windows-1252") {
      points = Array.from(bytes, byte => (byte >= 0x80 && byte <= 0x9f ? windows1252High[byte - 0x80] : byte));
    } else {
      const decoded = state.encoding === "utf-8" ? decodeUtf8(bytes, stream, state.fatal) : decodeUtf16(bytes, stream, state.fatal);
      points = decoded.points;
      pending = decoded.pending;
    }
    state.pending = bytes.slice(bytes.length - pending);
    if (!state.ignoreBOM && !state.bomSeen && points.length > 0) {
      if (points[0] === 0xfeff && state.encoding !== "windows-1252") {
        points.shift();
      }
      state.bomSeen = true;
    }
    if (!stream) {
      state.bomSeen = false;
      state.pending = new Uint8Array(0);
    }
    return stringOf(points);
  }

  get encoding() {
    return decoderOf(this).encoding;
  }

  get fatal() {
    return decoderOf(this).fatal;
  }

  get ignoreBOM() {
    return decoderOf(this).ignoreBOM;
  }

}

defineTag(TextDecoder, "TextDecoder");

// The characters a forgiving-base64 string may hold besides the alphabet: ASCII whitespace.
function isAsciiWhitespace(code) {
  return code === 0x09 || code === 0x0a || code === 0x0c || code === 0x0d || code === 0x20;
}

const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

function invalidCharacter() {
  return new DOMException("Invalid character", "InvalidCharacterError");
}

export function btoa(input) {
  if (arguments.length === 0) {
    throw new ERR_MISSING_ARGS("input");
  }
  const text = `${input}`;
  let result = "";
  for (let index = 0; index < text.length; index += 3) {
    const codes = [text.charCodeAt(index), text.charCodeAt(index + 1), text.charCodeAt(index + 2)];
    for (const code of codes) {
      if (code > 0xff) {
        throw invalidCharacter();
      }
    }
    const count = Math.min(3, text.length - index);
    const word = (codes[0] << 16) | ((count > 1 ? codes[1] : 0) << 8) | (count > 2 ? codes[2] : 0);
    result += alphabet[(word >> 18) & 63] + alphabet[(word >> 12) & 63];
    result += count > 1 ? alphabet[(word >> 6) & 63] : "=";
    result += count > 2 ? alphabet[word & 63] : "=";
  }
  return result;
}

export function atob(input) {
  if (arguments.length === 0) {
    throw new ERR_MISSING_ARGS("input");
  }
  const text = `${input}`;
  let count = 0;
  let equals = 0;
  const values = [];
  for (let index = 0; index < text.length; index++) {
    const code = text.charCodeAt(index);
    if (isAsciiWhitespace(code)) {
      continue;
    }
    count++;
    if (code === 0x3d) {
      equals++;
      if (equals > 2) {
        throw invalidCharacter();
      }
      continue;
    }
    const value = alphabet.indexOf(text[index]);
    if (value === -1 || equals > 0) {
      throw invalidCharacter();
    }
    values.push(value);
  }
  let remainder = count % 4;
  if (remainder === 0) {
    remainder = (count - equals) % 4;
  } else if (equals > 0) {
    throw invalidCharacter();
  }
  if (remainder === 1) {
    throw new DOMException("The string to be decoded is not correctly encoded.", "InvalidCharacterError");
  }
  let result = "";
  for (let index = 0; index < values.length; index += 4) {
    const count = Math.min(4, values.length - index);
    const word = (values[index] << 18) | ((values[index + 1] ?? 0) << 12) | ((values[index + 2] ?? 0) << 6) | (values[index + 3] ?? 0);
    result += String.fromCharCode((word >> 16) & 0xff);
    if (count > 2) {
      result += String.fromCharCode((word >> 8) & 0xff);
    }
    if (count > 3) {
      result += String.fromCharCode(word & 0xff);
    }
  }
  return result;
}

// Gives a class's prototype its Symbol.toStringTag and makes its methods and accessors
// enumerable, as WebIDL's are.
function defineTag(constructor, tag) {
  const prototype = constructor.prototype;
  for (const key of Object.getOwnPropertyNames(prototype)) {
    if (key !== "constructor") {
      const descriptor = Object.getOwnPropertyDescriptor(prototype, key);
      descriptor.enumerable = true;
      Object.defineProperty(prototype, key, descriptor);
    }
  }
  Object.defineProperty(prototype, Symbol.toStringTag, { value: tag, configurable: true });
}

for (const [name, value] of [["TextEncoder", TextEncoder], ["TextDecoder", TextDecoder]]) {
  Object.defineProperty(globalThis, name, { value, writable: true, enumerable: false, configurable: true });
}
for (const [name, value] of [["atob", atob], ["btoa", btoa]]) {
  Object.defineProperty(globalThis, name, { value, writable: true, enumerable: true, configurable: true });
}
