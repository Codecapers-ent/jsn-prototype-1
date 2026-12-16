//
// node:util/types, node's checks of what kind of built-in object a value is, which is also
// util.types. They are node:internal/util/types's, without isNativeError, which node deprecates
// (DEP0197). docs/node-modules.md explains how built-in modules work.
//

import types from "node:internal/util/types";

export const {
  isArgumentsObject, isArrayBuffer, isAsyncFunction, isBigIntObject, isBooleanObject, isDate,
  isExternal, isGeneratorFunction, isGeneratorObject, isMap, isMapIterator,
  isModuleNamespaceObject, isNumberObject, isPromise, isProxy, isRegExp, isSet, isSetIterator,
  isSharedArrayBuffer, isStringObject, isSymbolObject, isWeakMap, isWeakSet, isAnyArrayBuffer,
  isBoxedPrimitive, isArrayBufferView, isDataView, isTypedArray, isUint8Array,
  isUint8ClampedArray, isUint16Array, isUint32Array, isInt8Array, isInt16Array, isInt32Array,
  isFloat16Array, isFloat32Array, isFloat64Array, isBigInt64Array, isBigUint64Array, isKeyObject,
  isCryptoKey,
} = types;

export default {
  isArgumentsObject, isArrayBuffer, isAsyncFunction, isBigIntObject, isBooleanObject, isDate,
  isExternal, isGeneratorFunction, isGeneratorObject, isMap, isMapIterator,
  isModuleNamespaceObject, isNumberObject, isPromise, isProxy, isRegExp, isSet, isSetIterator,
  isSharedArrayBuffer, isStringObject, isSymbolObject, isWeakMap, isWeakSet, isAnyArrayBuffer,
  isBoxedPrimitive, isArrayBufferView, isDataView, isTypedArray, isUint8Array,
  isUint8ClampedArray, isUint16Array, isUint32Array, isInt8Array, isInt16Array, isInt32Array,
  isFloat16Array, isFloat32Array, isFloat64Array, isBigInt64Array, isBigUint64Array, isKeyObject,
  isCryptoKey,
};
