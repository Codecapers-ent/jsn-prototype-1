// The values built-ins hold, such as Math.PI and Number.MAX_SAFE_INTEGER, read by their names.
// jsn keeps a value only when the program names it, so each read below must find its value.

console.log("Math.PI:", Math.PI);
console.log("Math.E and Math.SQRT2:", Math.E, Math.SQRT2);
console.log("Math.LN2 + Math.LN10:", Math.LN2 + Math.LN10);
console.log("Number.MAX_SAFE_INTEGER:", Number.MAX_SAFE_INTEGER);
console.log("Number.EPSILON > 0:", Number.EPSILON > 0);
console.log("Number.NaN is NaN:", Number.isNaN(Number.NaN));
console.log("Symbol.iterator:", Symbol.iterator.toString());
console.log("Symbol.asyncIterator is a symbol:", typeof Symbol.asyncIterator);
console.log("Float64Array.BYTES_PER_ELEMENT:", Float64Array.BYTES_PER_ELEMENT);
console.log("a Uint16Array's BYTES_PER_ELEMENT:", new Uint16Array(2).BYTES_PER_ELEMENT);
console.log("trimLeft is trimStart:", String.prototype.trimLeft === String.prototype.trimStart);
console.log("toGMTString is toUTCString:", Date.prototype.toGMTString === Date.prototype.toUTCString);
const unscopables = Array.prototype[Symbol.unscopables];
console.log("Array.prototype[Symbol.unscopables]:", Object.getPrototypeOf(unscopables), unscopables.flat, unscopables.push);

