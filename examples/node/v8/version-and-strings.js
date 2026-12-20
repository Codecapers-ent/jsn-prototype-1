// node:v8's cachedDataVersionTag, setFlagsFromString and isStringOneByteRepresentation, with
// the checks of their arguments. The tag is a number the engine gives, the same on every
// call, so the example prints its type and that it does not change.
import { cachedDataVersionTag, isStringOneByteRepresentation, setFlagsFromString } from "node:v8";

const tag = cachedDataVersionTag();
console.log(typeof tag, Number.isInteger(tag), tag >= 0 && tag <= 0xffffffff, cachedDataVersionTag() === tag);

console.log(isStringOneByteRepresentation("plain ascii"), isStringOneByteRepresentation("caf\u00e9"));
console.log(isStringOneByteRepresentation("snow \u2603"), isStringOneByteRepresentation("\u{1F600}"));
console.log(isStringOneByteRepresentation(""), isStringOneByteRepresentation("a".repeat(100) + "b".repeat(100)));
for (const value of [undefined, 1, {}, ["a"]]) {
  try {
    isStringOneByteRepresentation(value);
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

console.log(setFlagsFromString("--no-lazy"), setFlagsFromString.length);
try {
  setFlagsFromString(5);
} catch (error) {
  console.log(error.name, error.code, error.message);
}
