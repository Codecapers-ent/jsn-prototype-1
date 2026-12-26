// util.types holds its checks in node's order, the types binding's first, and isKeyObject
// and isCryptoKey are enumerable but neither writable nor configurable. isNativeError is
// left out of the list because node deprecates it.
import util from "node:util";

const types = util.types;
console.log(Object.keys(types).filter((name) => name !== "isNativeError").join("\n"));
for (const name of ["isKeyObject", "isCryptoKey", "isMap", "isDataView"]) {
  const descriptor = Object.getOwnPropertyDescriptor(types, name);
  console.log(name, descriptor.writable, descriptor.enumerable, descriptor.configurable);
}
