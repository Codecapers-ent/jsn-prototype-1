// util.isDeepStrictEqual and util.isPartialDeepStrictEqual compare values as node:assert does.
import util from "node:util";

const map = () => new Map([[1, { b: [2, 3] }]]);
console.log(util.isDeepStrictEqual({ a: [1, 2, map()] }, { a: [1, 2, map()] }));
console.log(util.isDeepStrictEqual([1], ["1"]), util.isDeepStrictEqual(NaN, NaN), util.isDeepStrictEqual(-0, 0));
console.log(util.isDeepStrictEqual(new Set([1, {}]), new Set([{}, 1])), util.isDeepStrictEqual(new Set([1]), new Set([2])));
console.log(util.isDeepStrictEqual(new Date(1), new Date(1)), util.isDeepStrictEqual(/a/g, /a/i));
console.log(util.isDeepStrictEqual(Object.create(null), {}), util.isDeepStrictEqual([1, , 3], [1, undefined, 3]));
console.log(util.isDeepStrictEqual(new Error("x"), new Error("x")), util.isDeepStrictEqual(new Uint8Array([1]), new Uint8Array([1])));

const cycle = { name: "cycle" };
cycle.self = cycle;
const other = { name: "cycle" };
other.self = other;
console.log(util.isDeepStrictEqual(cycle, other));

console.log(util.isPartialDeepStrictEqual({ a: 1, b: 2 }, { a: 1 }), util.isPartialDeepStrictEqual({ a: 1 }, { a: 1, b: 2 }));
console.log(util.isPartialDeepStrictEqual([1, 2, 3], [1, 3]), util.isPartialDeepStrictEqual(new Set([1, 2]), new Set([2])));
