// A namespace re-exported by two modules resolves to one binding, and a namespace whose export
// names are array indexes is read, written and deleted by index as by name.
export * from "./first.js";
export * from "./second.js";
import { palette } from "./main.js";
import * as numbered from "./numbered.js";

console.log(palette.red, palette.blue, Object.keys(palette));
console.log(numbered[0], numbered["1"], numbered[2], Reflect.get(numbered, 1));
console.log(0 in numbered, Reflect.has(numbered, "1"), 2 in numbered);
console.log(Reflect.set(numbered, 0, "changed"), Reflect.deleteProperty(numbered, 1), delete numbered[2]);
console.log(Reflect.ownKeys(numbered), Object.keys(numbered));
for (const key in numbered) {
  console.log(typeof key, key);
}
console.log(numbered);
