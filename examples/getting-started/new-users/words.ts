import { readFileSync } from "node:fs";
import { countWords } from "./count.ts";

const file = process.argv.at(-1)!;
const text = readFileSync(file, "utf8");

for (const { word, count } of countWords(text).slice(0, 3)) {
  console.log(`${word}: ${count}`);
}
