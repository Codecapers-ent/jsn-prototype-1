// util.format and util.inspect: placeholders, the depth of nested values, custom inspection
// and the default options.
import util, { format, inspect } from "node:util";

console.log(format("%s is %d years and %i%% %j", "Bob", 42.5, 7.9, { a: 1 }));
console.log(format(1, "x", { y: [1, 2] }), format("%%s", "left over"));
console.log(util.formatWithOptions({ colors: false }, "%s and %O", "text", { a: 1 }));

const nested = { a: { b: { c: { d: 1 } } } };
console.log(inspect(nested));
console.log(inspect(nested, { depth: 0 }));
console.log(inspect(nested, { depth: null }));
console.log(inspect(nested, false, 1));
console.log(inspect("text"), inspect([1, "two", null]), inspect(new Map([[1, { a: 2 }]])));

class Point {
  constructor(x, y) {
    this.x = x;
    this.y = y;
  }
  [inspect.custom](depth, options, inspectValue) {
    return `Point(${inspectValue(this.x)}, ${inspectValue(this.y)}) at depth ${depth}`;
  }
}
console.log(inspect(new Point(1, [2])), inspect.custom === Symbol.for("nodejs.util.inspect.custom"));
console.log(inspect.defaultOptions.depth, typeof inspect.colors.red, util.stripVTControlCharacters("\u001b[31mred\u001b[39m"));
