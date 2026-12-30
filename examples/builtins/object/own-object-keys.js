// Keys worked out as the program runs, on objects the program makes itself. `key in object`
// asks the object and its prototype chain, so jsn keeps every member of Object.prototype for an
// object literal, and of Array.prototype too for an array literal, and nothing else. An object
// with no prototype hands out only its own properties.

const colors = { red: "#f00", green: "#0f0" };
function isColor(name) {
  return name in colors;
}
for (const name of ["red", "blue", "toString", "hasOwnProperty", "valueOf", "__proto__", "map"]) {
  console.log(name, "in colors:", isColor(name));
}

const list = [10, 20];
function inList(key) {
  return key in list;
}
for (const key of [0, 2, "length", "push", "flatMap", "at", "toSorted", "isPrototypeOf", "padStart"]) {
  console.log(key, "in list:", inList(key));
}
console.log("Symbol.iterator in list:", inList(Symbol.iterator), "Symbol.unscopables in list:", inList(Symbol.unscopables));

const table = { __proto__: null, one: 1, two: 2 };
function lookUp(key) {
  return key in table ? table[key] : "none";
}
for (const key of ["one", "two", "toString", "constructor"]) {
  console.log("table[" + key + "]:", lookUp(key));
}
table.three = 3;
console.log("after adding three:", lookUp("three"), table.three);
