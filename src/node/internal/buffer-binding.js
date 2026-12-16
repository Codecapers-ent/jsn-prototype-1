//
// node:internal/buffer-binding: what node's lib/buffer.js and lib/internal/buffer.js read from
// internalBinding('buffer') and internal/util, built on the natives in
// src/runtime/builtins/node-buffer.zig, which reach this module as import.meta.jsn. The slices
// and writes take node's arguments: a slice (buf, start, end), a write (buf, string, offset,
// length). Copying, filling and swapping bytes are typed array methods here, where node uses C++.
// docs/node-modules.md explains how built-in modules work.
//

import { ERR_UNKNOWN_ENCODING } from "node:internal/errors";
import { atob as globalAtob, btoa as globalBtoa } from "node:internal/globals/encoding";

const native = import.meta.jsn;

// The numbers of node's encodings as the natives read them.
export const encodingsMap = { __proto__: null, utf8: 0, utf16le: 1, latin1: 2, ascii: 3, base64: 4, base64url: 5, hex: 6 };

export const kMaxLength = native.bufferMaxLength;
export const kStringMaxLength = native.stringMaxLength;
export const kIsEncodingSymbol = Symbol("kIsEncodingSymbol");
export const customInspectSymbol = Symbol.for("nodejs.util.inspect.custom");
export const atob = globalAtob;
export const btoa = globalBtoa;

const TypedArrayPrototype = Object.getPrototypeOf(Uint8Array.prototype);
const typedArraySet = TypedArrayPrototype.set;
const typedArraySubarray = TypedArrayPrototype.subarray;
const typedArrayFill = TypedArrayPrototype.fill;

// node's normalizeEncoding, from lib/internal/util.js: the canonical name of an encoding, or
// undefined for one node does not know.
export function normalizeEncoding(enc) {
  if (enc == null || enc === "utf8" || enc === "utf-8") return "utf8";
  return slowCases(enc);
}

function slowCases(enc) {
  switch (enc.length) {
    case 4:
      if (enc === "UTF8") return "utf8";
      if (enc === "ucs2" || enc === "UCS2") return "utf16le";
      enc = `${enc}`.toLowerCase();
      if (enc === "utf8") return "utf8";
      if (enc === "ucs2") return "utf16le";
      break;
    case 3:
      if (enc === "hex" || enc === "HEX" || `${enc}`.toLowerCase() === "hex") return "hex";
      break;
    case 5:
      if (enc === "ascii") return "ascii";
      if (enc === "ucs-2") return "utf16le";
      if (enc === "UTF-8") return "utf8";
      if (enc === "ASCII") return "ascii";
      if (enc === "UCS-2") return "utf16le";
      enc = `${enc}`.toLowerCase();
      if (enc === "utf-8") return "utf8";
      if (enc === "ascii") return "ascii";
      if (enc === "ucs-2") return "utf16le";
      break;
    case 6:
      if (enc === "base64") return "base64";
      if (enc === "latin1" || enc === "binary") return "latin1";
      if (enc === "BASE64") return "base64";
      if (enc === "LATIN1" || enc === "BINARY") return "latin1";
      enc = `${enc}`.toLowerCase();
      if (enc === "base64") return "base64";
      if (enc === "latin1" || enc === "binary") return "latin1";
      break;
    case 7:
      if (enc === "utf16le" || enc === "UTF16LE" || `${enc}`.toLowerCase() === "utf16le") return "utf16le";
      break;
    case 8:
      if (enc === "utf-16le" || enc === "UTF-16LE" || `${enc}`.toLowerCase() === "utf-16le") return "utf16le";
      break;
    case 9:
      if (enc === "base64url" || enc === "BASE64URL" || `${enc}`.toLowerCase() === "base64url") return "base64url";
      break;
    default:
      if (enc === "") return "utf8";
  }
}

// node's lazyDOMException: a DOMException made only when it is thrown.
export function lazyDOMException(message, name) {
  return new DOMException(message, name);
}

// The slices: the string of a buffer's bytes from start to end in each encoding.
function slicer(encoding) {
  return (buf, start, end) => native.bufferSlice(buf, encoding, start, end);
}
export const utf8Slice = slicer(0);
export const ucs2Slice = slicer(1);
export const latin1Slice = slicer(2);
export const asciiSlice = slicer(3);
export const base64Slice = slicer(4);
export const base64urlSlice = slicer(5);
export const hexSlice = slicer(6);

// The writes: a string into a buffer from offset, at most length bytes, giving how many.
function writer(encoding) {
  return (buf, string, offset = 0, length = buf.byteLength - offset) =>
    native.bufferWrite(buf, string, encoding, offset, length);
}
export const utf8WriteStatic = writer(0);
export const ucs2Write = writer(1);
export const latin1WriteStatic = writer(2);
export const asciiWriteStatic = writer(3);
export const base64Write = writer(4);
export const base64urlWrite = writer(5);
export const hexWrite = writer(6);

export const byteLengthUtf8 = native.byteLengthUtf8;
export const stringLengthUtf8 = native.stringLengthUtf8;
export const isUtf8 = native.isUtf8;
export const isAscii = native.isAscii;
export const isLatin1 = native.isLatin1;

// node's byteLengthUtf8Fast gives -1 when it cannot count; the native always can.
export function byteLengthUtf8Fast(string) {
  return native.byteLengthUtf8(string);
}

export function compare(a, b) {
  return native.bufferCompare(a, b);
}

export function compareOffset(source, target, targetStart, sourceStart, targetEnd, sourceEnd) {
  return native.bufferCompare(source, target, sourceStart, sourceEnd, targetStart, targetEnd);
}

// Copies nb bytes of source from sourceStart into target at targetStart, giving how many.
export function copy(source, target, targetStart, sourceStart, nb) {
  const from = new Uint8Array(source.buffer, source.byteOffset + sourceStart, nb);
  typedArraySet.call(new Uint8Array(target.buffer, target.byteOffset, target.byteLength), from, targetStart);
  return nb;
}

// Fills buf from offset to end with a string in an encoding or a view's bytes, repeated: -1
// when the value makes no bytes, -2 when the range is outside the buffer.
export function fill(buf, value, offset, end, encoding) {
  if (offset > end || end > buf.byteLength) return -2;
  const bytes = new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
  let pattern;
  if (typeof value === "string") {
    const enc = normalizeEncoding(encoding);
    if (enc === undefined) throw new ERR_UNKNOWN_ENCODING(encoding);
    const length = enc === "utf8" ? native.byteLengthUtf8(value) : enc === "utf16le" ? value.length * 2 : value.length;
    pattern = new Uint8Array(length);
    pattern = typedArraySubarray.call(pattern, 0, native.bufferWrite(pattern, value, encodingsMap[enc], 0, length));
  } else if (ArrayBuffer.isView(value)) {
    pattern = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  } else {
    typedArrayFill.call(bytes, value & 255, offset, end);
    return 0;
  }
  if (pattern.length === 0) return -1;
  const total = end - offset;
  if (total === 0) return 0;
  typedArraySet.call(bytes, typedArraySubarray.call(pattern, 0, Math.min(pattern.length, total)), offset);
  let filled = Math.min(pattern.length, total);
  while (filled < total) {
    const chunk = Math.min(filled, total - filled);
    bytes.copyWithin(offset + filled, offset, offset + chunk);
    filled += chunk;
  }
  return 0;
}

// The first `end` bytes of a buffer, the range node's searches look in.
function searchRange(buffer, end) {
  if (end === undefined || !(end < buffer.byteLength)) return buffer;
  return new Uint8Array(buffer.buffer, buffer.byteOffset, end > 0 ? Math.trunc(end) : 0);
}

export function indexOfBuffer(buffer, value, byteOffset, encoding, dir, end) {
  return native.bufferIndexOf(searchRange(buffer, end), value, byteOffset, encoding === encodingsMap.utf16le, dir);
}

export function indexOfNumber(buffer, value, byteOffset, dir, end) {
  return native.bufferIndexOfByte(searchRange(buffer, end), value, byteOffset, dir);
}

export function indexOfString(buffer, value, byteOffset, encoding, dir, end) {
  const length = encoding === encodingsMap.utf8 ? native.byteLengthUtf8(value) : encoding === encodingsMap.utf16le ? value.length * 2 : value.length;
  const needle = new Uint8Array(length);
  native.bufferWrite(needle, value, encoding, 0, length);
  return indexOfBuffer(buffer, needle, byteOffset, encoding, dir, end);
}

function swapper(size) {
  return (buf) => {
    const bytes = new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
    for (let i = 0; i < bytes.length; i += size) {
      for (let low = i, high = i + size - 1; low < high; low++, high--) {
        const byte = bytes[low];
        bytes[low] = bytes[high];
        bytes[high] = byte;
      }
    }
    return buf;
  };
}
export const swap16 = swapper(2);
export const swap32 = swapper(4);
export const swap64 = swapper(8);

// node's createUnsafeArrayBuffer gives memory it has not cleared; jsn's is always cleared.
export function createUnsafeArrayBuffer(size) {
  return new ArrayBuffer(size);
}

// jsn's ArrayBuffer memory always starts 8-byte aligned, and a program cannot see addresses, so
// a buffer starts aligned at offset 0.
export function arrayBufferAlignedOffset(buffer, alignment) {
  return 0;
}

// Only worker threads transfer buffers, and jsn has none, so marking one changes nothing.
export function setDetachKey(buffer, key) {}

// node's getOwnNonIndexProperties: the own keys of an object that are not array indices,
// enumerable only when filter is ONLY_ENUMERABLE.
export const ALL_PROPERTIES = 0;
export const ONLY_ENUMERABLE = 2;
export function getOwnNonIndexProperties(target, filter) {
  const keys = [];
  for (const key of Reflect.ownKeys(target)) {
    if (typeof key === "string" && `${+key >>> 0}` === key && +key >>> 0 !== 4294967295) continue;
    if (filter === ONLY_ENUMERABLE && !Object.prototype.propertyIsEnumerable.call(target, key)) continue;
    keys.push(key);
  }
  return keys;
}
