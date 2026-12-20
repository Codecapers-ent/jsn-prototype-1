// node:v8's serialize writes V8's wire format, version 15, byte for byte: each value here is
// printed as the hex of its bytes, which node and jsn must agree on, and read back with
// deserialize. Errors and functions are left out: their bytes hold the engine's own stack
// and source text.
import { deserialize, serialize } from "node:v8";

const values = [
  1, -1, 2 ** 31, 1.5, -0, NaN, "abc", "h\u00e9\u4e2d", "\u00e9", true, false, undefined, null,
  { a: 1, b: "x" }, { 1: "a", b: 2 }, [1, 2, 3], [1, 2.5], [1, "a", 1.5], [1, , 3],
  new Date(0), /ab+c/gimsuy, /x/dv, 123n, -(2n ** 70n), 0n,
  new Map([[1, "a"]]), new Set(["x"]), new ArrayBuffer(3),
  new Uint8Array([1, 2, 3]), Buffer.from("hi"), new Float64Array([1]), new DataView(new ArrayBuffer(2)),
  new Uint16Array(2), new BigInt64Array(1),
  [new Number(3), new String("s"), new Boolean(false), Object(1n)],
  new (class Point { constructor() { this.x = 1; } })(),
  new ArrayBuffer(2, { maxByteLength: 4 }),
  Object.assign([1], { p: "q" }),
  { 4294967294: 1, 2147483648: 2 },
];
for (const value of values) {
  const bytes = serialize(value);
  console.log(bytes.toString("hex"), deserialize(bytes));
}

const cycle = {};
cycle.self = cycle;
const shared = { n: 1 };
console.log(serialize(cycle).toString("hex"), serialize([shared, shared]).toString("hex"));
const back = deserialize(serialize([shared, shared]));
console.log(back[0] === back[1], deserialize(serialize(cycle)).self.self === deserialize(serialize(cycle)).self);
