//
// node:internal/primordials, node's primordials: JavaScript's built-ins under names of their own,
// such as ArrayPrototypePush(array, value) for Array.prototype.push, taken when the module first
// runs. Node's own modules reach every built-in through these, so a program that changes
// Array.prototype.push cannot change how they work. jsn's copies of node's modules destructure
// them from this module's default export, as node's code does from its `primordials` object,
// which lets them keep node's code as it is. It follows node's
// lib/internal/per_context/primordials.js: a constructor's own properties get its name in front,
// its prototype's get `<Name>Prototype` in front with `this` moved to the first argument,
// accessors become `<Name>PrototypeGet<Key>` functions, and symbol keys are named `Symbol<Name>`.
// The Safe classes node keeps beside them are the ordinary classes here. docs/node-modules.md
// explains how built-in modules work.
//

const uncurryThis = Function.prototype.bind.bind(Function.prototype.call);
const applyBind = Function.prototype.bind.bind(Function.prototype.apply);

const primordials = { __proto__: null };

function keyName(key) {
  if (typeof key === "symbol") {
    const name = key.description.slice("Symbol.".length);
    return `Symbol${name[0].toUpperCase()}${name.slice(1)}`;
  }
  return `${key[0].toUpperCase()}${key.slice(1)}`;
}

function copyProperties(source, prefix, uncurry) {
  for (const key of Reflect.ownKeys(source)) {
    if (typeof key === "string" && (key === "constructor" || key === "prototype" || key === "caller" || key === "arguments")) {
      continue;
    }
    if (typeof key === "symbol" && !key.description?.startsWith("Symbol.")) {
      continue;
    }
    const name = `${prefix}${keyName(key)}`;
    const descriptor = Reflect.getOwnPropertyDescriptor(source, key);
    if ("get" in descriptor) {
      if (descriptor.get) {
        primordials[`${prefix}Get${keyName(key)}`] = uncurry ? uncurryThis(descriptor.get) : descriptor.get;
      }
      if (descriptor.set) {
        primordials[`${prefix}Set${keyName(key)}`] = uncurry ? uncurryThis(descriptor.set) : descriptor.set;
      }
    } else if (uncurry && typeof descriptor.value === "function") {
      primordials[name] = uncurryThis(descriptor.value);
      primordials[`${name}Apply`] = applyBind(descriptor.value);
    } else {
      primordials[name] = descriptor.value;
    }
  }
}

const TypedArray = Object.getPrototypeOf(Uint8Array);

const constructors = {
  AggregateError, Array, ArrayBuffer, BigInt, BigInt64Array, BigUint64Array, Boolean, DataView,
  Date, Error, EvalError, FinalizationRegistry, Float16Array: globalThis.Float16Array,
  Float32Array, Float64Array, Function, Int16Array, Int32Array, Int8Array, Map, Number, Object,
  Promise, RangeError, ReferenceError, RegExp, Set, String, Symbol, SyntaxError, TypedArray,
  TypeError, URIError, Uint16Array, Uint32Array, Uint8Array, Uint8ClampedArray, WeakMap, WeakRef,
  WeakSet,
};

for (const [name, constructor] of Object.entries(constructors)) {
  if (constructor === undefined) {
    continue;
  }
  primordials[name] = constructor;
  copyProperties(constructor, name, false);
  if (constructor.prototype) {
    copyProperties(constructor.prototype, `${name}Prototype`, true);
  }
}

for (const [name, namespace] of Object.entries({ JSON, Math, Reflect, Atomics: globalThis.Atomics })) {
  if (namespace !== undefined) {
    primordials[name] = namespace;
    copyProperties(namespace, name, false);
  }
}

for (const name of ["decodeURI", "decodeURIComponent", "encodeURI", "encodeURIComponent", "globalThis", "isFinite", "isNaN", "parseFloat", "parseInt"]) {
  primordials[name] = globalThis[name];
}

primordials.uncurryThis = uncurryThis;
primordials.applyBind = applyBind;
primordials.FunctionPrototypeSymbolHasInstance = uncurryThis(Function.prototype[Symbol.hasInstance]);
primordials.SafeMap = Map;
primordials.SafeSet = Set;
primordials.SafeWeakMap = WeakMap;
primordials.SafeWeakSet = WeakSet;
primordials.SafeWeakRef = WeakRef;
primordials.SafeFinalizationRegistry = FinalizationRegistry;
primordials.SafePromisePrototypeFinally = (promise, onFinally) => Promise.prototype.finally.call(promise, onFinally);
primordials.SafePromiseAll = promises => Promise.all(promises);
primordials.SafePromiseAllReturnVoid = promises => Promise.all(promises).then(() => undefined);
primordials.SafeArrayIterator = function SafeArrayIterator(array) {
  return array[Symbol.iterator]();
};
primordials.SafeStringIterator = function SafeStringIterator(text) {
  return text[Symbol.iterator]();
};
primordials.ArrayPrototypeSymbolIterator = uncurryThis(Array.prototype[Symbol.iterator]);
primordials.hardenRegExp = regexp => regexp;
// Promise's static methods need Promise as this, so node binds them, letting a builtin call
// PromiseResolve(value) or PromiseReject(error) on its own.
for (const key of Object.getOwnPropertyNames(Promise)) {
  const { value } = Reflect.getOwnPropertyDescriptor(Promise, key);
  if (typeof value === "function") {
    primordials[`Promise${key[0].toUpperCase()}${key.slice(1)}`] = value.bind(Promise);
  }
}

Object.freeze(primordials);

export default primordials;
