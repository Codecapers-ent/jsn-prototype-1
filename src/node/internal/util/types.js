//
// node:internal/util/types, node's checks of what kind of built-in object a value is, which
// node:util/types and util.types give and node's other modules use. Node asks V8 for most of them; jsn asks its runtime, through import.meta.jsn's
// typeTag, which names the class of an object as object-layout.zig keeps it, such as "map" or
// "promise". The typed array checks are node's own, which read %TypedArray%.prototype's
// Symbol.toStringTag getter. isNativeError is here only for node's own modules: node:util/types
// leaves it out, because node deprecates it (DEP0197). isExternal, isKeyObject and isCryptoKey are always false, because jsn has no external values
// and no node:crypto yet. docs/node-modules.md explains how built-in modules work.
//

const native = import.meta.jsn;

const typedArrayTag = Object.getOwnPropertyDescriptor(
  Object.getPrototypeOf(Uint8Array.prototype), Symbol.toStringTag).get;

function tagIs(tag) {
  return value => native.typeTag(value) === tag;
}

function typedArrayTagOf(value) {
  return typedArrayTag.call(value);
}

export const isArgumentsObject = tagIs("arguments");
export const isArrayBuffer = tagIs("array_buffer");
export const isAsyncFunction = value => {
  const tag = native.typeTag(value);
  return tag === "async_function" || tag === "async_generator_function";
};
export const isBigIntObject = tagIs("bigint_wrapper");
export const isBooleanObject = tagIs("boolean_wrapper");
export const isDate = tagIs("date");
export const isExternal = value => false;
export const isGeneratorFunction = value => {
  const tag = native.typeTag(value);
  return tag === "generator_function" || tag === "async_generator_function";
};
export const isGeneratorObject = value => {
  const tag = native.typeTag(value);
  return tag === "generator" || tag === "async_generator";
};
export const isMap = tagIs("map");
export const isMapIterator = tagIs("map_iterator");
export const isNativeError = tagIs("error");
export const isModuleNamespaceObject = tagIs("module_namespace");
export const isNumberObject = tagIs("number_wrapper");
export const isPromise = tagIs("promise");
export const isProxy = tagIs("proxy");
export const isRegExp = tagIs("regexp");
export const isSet = tagIs("set");
export const isSetIterator = tagIs("set_iterator");
export const isSharedArrayBuffer = tagIs("shared_array_buffer");
export const isStringObject = tagIs("string_wrapper");
export const isSymbolObject = tagIs("symbol_wrapper");
export const isWeakMap = tagIs("weak_map");
export const isWeakSet = tagIs("weak_set");
export const isAnyArrayBuffer = value => {
  const tag = native.typeTag(value);
  return tag === "array_buffer" || tag === "shared_array_buffer";
};
export const isBoxedPrimitive = value => {
  switch (native.typeTag(value)) {
    case "number_wrapper":
    case "string_wrapper":
    case "boolean_wrapper":
    case "bigint_wrapper":
    case "symbol_wrapper":
      return true;
    default:
      return false;
  }
};
export const isArrayBufferView = ArrayBuffer.isView;

export function isDataView(value) {
  return ArrayBuffer.isView(value) && typedArrayTagOf(value) === undefined;
}

export function isTypedArray(value) {
  return typedArrayTagOf(value) !== undefined;
}

export function isUint8Array(value) {
  return typedArrayTagOf(value) === "Uint8Array";
}

export function isUint8ClampedArray(value) {
  return typedArrayTagOf(value) === "Uint8ClampedArray";
}

export function isUint16Array(value) {
  return typedArrayTagOf(value) === "Uint16Array";
}

export function isUint32Array(value) {
  return typedArrayTagOf(value) === "Uint32Array";
}

export function isInt8Array(value) {
  return typedArrayTagOf(value) === "Int8Array";
}

export function isInt16Array(value) {
  return typedArrayTagOf(value) === "Int16Array";
}

export function isInt32Array(value) {
  return typedArrayTagOf(value) === "Int32Array";
}

export function isFloat16Array(value) {
  return typedArrayTagOf(value) === "Float16Array";
}

export function isFloat32Array(value) {
  return typedArrayTagOf(value) === "Float32Array";
}

export function isFloat64Array(value) {
  return typedArrayTagOf(value) === "Float64Array";
}

export function isBigInt64Array(value) {
  return typedArrayTagOf(value) === "BigInt64Array";
}

export function isBigUint64Array(value) {
  return typedArrayTagOf(value) === "BigUint64Array";
}

export function isKeyObject(value) {
  return false;
}

export function isCryptoKey(value) {
  return false;
}

// The checks node's runtime gives natively have an empty name and a length of 0, so these do
// too.
const types = {
  isNativeError, isArgumentsObject, isArrayBuffer, isAsyncFunction, isBigIntObject, isBooleanObject, isDate,
  isExternal, isGeneratorFunction, isGeneratorObject, isMap, isMapIterator,
  isModuleNamespaceObject, isNumberObject, isPromise, isProxy, isRegExp, isSet, isSetIterator,
  isSharedArrayBuffer, isStringObject, isSymbolObject, isWeakMap, isWeakSet, isAnyArrayBuffer,
  isBoxedPrimitive, isArrayBufferView, isDataView, isTypedArray, isUint8Array,
  isUint8ClampedArray, isUint16Array, isUint32Array, isInt8Array, isInt16Array, isInt32Array,
  isFloat16Array, isFloat32Array, isFloat64Array, isBigInt64Array, isBigUint64Array, isKeyObject,
  isCryptoKey,
};
for (const check of [
  isArgumentsObject, isArrayBuffer, isAsyncFunction, isBigIntObject, isBooleanObject, isDate,
  isExternal, isGeneratorFunction, isGeneratorObject, isMap, isMapIterator,
  isModuleNamespaceObject, isNumberObject, isPromise, isProxy, isRegExp, isSet, isSetIterator,
  isSharedArrayBuffer, isStringObject, isSymbolObject, isWeakMap, isWeakSet, isAnyArrayBuffer,
  isBoxedPrimitive, isNativeError,
]) {
  Object.defineProperty(check, "name", { value: "" });
  Object.defineProperty(check, "length", { value: 0 });
}

export default types;
