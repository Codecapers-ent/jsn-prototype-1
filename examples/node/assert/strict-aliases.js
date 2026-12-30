// assert.strict and a strict Assert hold strictEqual, deepStrictEqual, notStrictEqual and
// notDeepStrictEqual under the names equal, deepEqual, notEqual and notDeepEqual. This program
// calls them by those names alone, so jsn must keep each under both of its names
// (docs/tree-shaking.md).
import assert from "node:assert";

const { equal, deepEqual, notEqual, notDeepEqual } = assert.strict;
equal(1, 1);
deepEqual({ a: [1] }, { a: [1] });
notEqual(1, 2);
notDeepEqual({ a: 1 }, { a: 2 });
try {
  equal(1, "1");
} catch (error) {
  console.log(error.code, error.operator);
}
const strict = new assert.Assert({ strict: true });
try {
  strict.deepEqual([1], ["1"]);
} catch (error) {
  console.log(error.code, error.operator);
}
console.log("done");
