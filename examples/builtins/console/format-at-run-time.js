// A format string and values that only arrive as the program runs: the console's %j and property
// lookups on strings and numbers must work although no literal holds a format directive, since
// the program is not plain console output (docs/tree-shaking.md).
const percent = String.fromCharCode(37);
const format = [percent + "j", percent + "s", percent + "d"].join(" ");
console.log(format, { a: [1, "two"] }, "text", 42);
const word = ["he", "llo"].join("");
console.log(word.toUpperCase(), word.length, word.at(-1));
const number = Number(word.length) * 2.5;
console.log(number.toFixed(2), number.toString(16));
const symbol = Symbol(word);
console.log(symbol.description, symbol.toString());
console.log(typeof (10n).toLocaleString, true.toString());
