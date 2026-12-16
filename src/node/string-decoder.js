//
// node:string_decoder: node's StringDecoder, which turns a series of buffers into strings
// without breaking a character whose bytes fall across two of them. It is built into jsn and
// compiled into a program that imports it. The StringDecoder below follows lib/string_decoder.js;
// the decode and flush functions, which node writes in C++ in src/string_decoder.cc, are written
// here in JavaScript over node:buffer's slices, with the same state in the same byte layout, so
// lastChar, lastNeed and lastTotal read as they do in node. docs/node-modules.md explains how
// built-in modules work.
//

import { Buffer } from "node:buffer";
import {
  encodingsMap,
  normalizeEncoding,
  utf8Slice,
  ucs2Slice,
  latin1Slice,
  asciiSlice,
  base64Slice,
  base64urlSlice,
  hexSlice,
} from "node:internal/buffer-binding";
import { ERR_INVALID_ARG_TYPE, ERR_INVALID_THIS, ERR_UNKNOWN_ENCODING } from "node:internal/errors";

// The layout of a decoder's state, as src/string_decoder.h gives it: up to four bytes of an
// unfinished character, how many bytes it still needs, how many it has, and the encoding.
const kIncompleteCharactersStart = 0;
const kIncompleteCharactersEnd = 4;
const kMissingBytes = 4;
const kBufferedBytes = 5;
const kEncodingField = 6;
const kSize = 7;

const kNativeDecoder = Symbol("kNativeDecoder");

const UTF8 = encodingsMap.utf8;
const UCS2 = encodingsMap.utf16le;
const BASE64 = encodingsMap.base64;
const BASE64URL = encodingsMap.base64url;

const slices = [];
slices[encodingsMap.utf8] = utf8Slice;
slices[encodingsMap.utf16le] = ucs2Slice;
slices[encodingsMap.latin1] = latin1Slice;
slices[encodingsMap.ascii] = asciiSlice;
slices[encodingsMap.base64] = base64Slice;
slices[encodingsMap.base64url] = base64urlSlice;
slices[encodingsMap.hex] = hexSlice;

const TypedArrayPrototypeSubarray = Object.getPrototypeOf(Uint8Array.prototype).subarray;

// The bytes of a Buffer, TypedArray or DataView as a Uint8Array over the same memory.
function bytesOf(view) {
  return new Uint8Array(view.buffer, view.byteOffset, view.byteLength);
}

// The string of the bytes data[start, end) in the encoding.
function makeString(data, start, end, encoding) {
  if (start >= end) return "";
  return slices[encoding](data, start, end);
}

// node's DecodeData: the string of a chunk, finishing the character the last chunk left
// unfinished and keeping back the start of one this chunk leaves unfinished.
function decode(state, view) {
  const encoding = state[kEncodingField];
  const data = bytesOf(view);
  if (encoding !== UTF8 && encoding !== UCS2 && encoding !== BASE64 && encoding !== BASE64URL) {
    return makeString(data, 0, data.length, encoding);
  }
  let start = 0;
  let nread = data.length;
  let prepend;
  if (state[kMissingBytes] > 0) {
    if (encoding === UTF8) {
      // A byte that should continue the character but does not ends it there, and starts a
      // new one, as V8's decoder would see it.
      for (let i = 0; i < nread && i < state[kMissingBytes]; ++i) {
        if ((data[start + i] & 0xc0) !== 0x80) {
          state[kMissingBytes] = 0;
          state.set(data.subarray(start, start + i), state[kBufferedBytes]);
          state[kBufferedBytes] += i;
          start += i;
          nread -= i;
          break;
        }
      }
    }
    const found = Math.min(nread, state[kMissingBytes]);
    state.set(data.subarray(start, start + found), state[kBufferedBytes]);
    start += found;
    nread -= found;
    state[kMissingBytes] -= found;
    state[kBufferedBytes] += found;
    if (state[kMissingBytes] === 0) {
      prepend = makeString(state, 0, state[kBufferedBytes], encoding);
      state[kBufferedBytes] = 0;
    }
  }
  if (nread === 0) return prepend === undefined ? "" : prepend;

  const last = start + nread - 1;
  if (encoding === UTF8 && data[last] & 0x80) {
    // The chunk ends inside a character: find where it starts and how long it should be.
    for (let i = last; ; --i) {
      state[kBufferedBytes]++;
      if ((data[i] & 0xc0) === 0x80) {
        if (state[kBufferedBytes] >= 4 || i === start) {
          state[kBufferedBytes] = 0;
          break;
        }
      } else {
        if ((data[i] & 0xe0) === 0xc0) state[kMissingBytes] = 2;
        else if ((data[i] & 0xf0) === 0xe0) state[kMissingBytes] = 3;
        else if ((data[i] & 0xf8) === 0xf0) state[kMissingBytes] = 4;
        else {
          state[kBufferedBytes] = 0;
          break;
        }
        if (state[kBufferedBytes] >= state[kMissingBytes]) {
          state[kMissingBytes] = 0;
          state[kBufferedBytes] = 0;
        }
        state[kMissingBytes] -= state[kBufferedBytes];
        break;
      }
    }
  } else if (encoding === UCS2) {
    if (nread % 2 === 1) {
      state[kBufferedBytes] = 1;
      state[kMissingBytes] = 1;
    } else if ((data[last] & 0xfc) === 0xd8) {
      state[kBufferedBytes] = 2;
      state[kMissingBytes] = 2;
    }
  } else if (encoding === BASE64 || encoding === BASE64URL) {
    state[kBufferedBytes] = nread % 3;
    if (state[kBufferedBytes] > 0) state[kMissingBytes] = 3 - state[kBufferedBytes];
  }
  if (state[kBufferedBytes] > 0) {
    nread -= state[kBufferedBytes];
    state.set(data.subarray(start + nread, start + nread + state[kBufferedBytes]), 0);
  }
  const body = makeString(data, start, start + nread, encoding);
  return prepend === undefined ? body : prepend + body;
}

// node's FlushData: the string of what is left of an unfinished character, which then empties.
function flush(state) {
  const encoding = state[kEncodingField];
  if (encoding === UCS2 && state[kBufferedBytes] % 2 === 1) {
    // A single trailing byte is dropped, as node's decoder does.
    state[kMissingBytes]--;
    state[kBufferedBytes]--;
  }
  if (state[kBufferedBytes] === 0) return "";
  const ret = makeString(state, 0, state[kBufferedBytes], encoding);
  state[kMissingBytes] = 0;
  state[kBufferedBytes] = 0;
  return ret;
}

//
// StringDecoder provides an interface for efficiently splitting a series of buffers into a
// series of JS strings without breaking apart multibyte characters.
//
export function StringDecoder(encoding) {
  this.encoding = normalizeEncoding(encoding);
  if (this.encoding === undefined) {
    throw new ERR_UNKNOWN_ENCODING(encoding);
  }
  this[kNativeDecoder] = Buffer.alloc(kSize);
  this[kNativeDecoder][kEncodingField] = encodingsMap[this.encoding];
}

//
// Returns a decoded string, omitting any incomplete multi-byte characters at the end of the
// Buffer, TypedArray or DataView.
//
StringDecoder.prototype.write = function write(buf) {
  if (typeof buf === "string") return buf;
  if (!ArrayBuffer.isView(buf)) throw new ERR_INVALID_ARG_TYPE("buf", ["Buffer", "TypedArray", "DataView"], buf);
  if (!this[kNativeDecoder]) {
    throw new ERR_INVALID_THIS("StringDecoder");
  }
  return decode(this[kNativeDecoder], buf);
};

//
// Returns any remaining input stored in the internal buffer as a string. After end() is
// called, the decoder can be reused for new input.
//
StringDecoder.prototype.end = function end(buf) {
  const ret = buf === undefined ? "" : this.write(buf);
  if (this[kNativeDecoder][kBufferedBytes] > 0) return ret + flush(this[kNativeDecoder]);
  return ret;
};

// Undocumented legacy method: decodes buf from offset on, forgetting an unfinished character.
StringDecoder.prototype.text = function text(buf, offset) {
  this[kNativeDecoder][kMissingBytes] = 0;
  this[kNativeDecoder][kBufferedBytes] = 0;
  return this.write(TypedArrayPrototypeSubarray.call(buf, offset));
};

Object.defineProperties(StringDecoder.prototype, {
  lastChar: {
    __proto__: null,
    configurable: true,
    enumerable: true,
    get() {
      return TypedArrayPrototypeSubarray.call(this[kNativeDecoder], kIncompleteCharactersStart, kIncompleteCharactersEnd);
    },
  },
  lastNeed: {
    __proto__: null,
    configurable: true,
    enumerable: true,
    get() {
      return this[kNativeDecoder][kMissingBytes];
    },
  },
  lastTotal: {
    __proto__: null,
    configurable: true,
    enumerable: true,
    get() {
      return this[kNativeDecoder][kBufferedBytes] + this[kNativeDecoder][kMissingBytes];
    },
  },
});

export default { StringDecoder };
