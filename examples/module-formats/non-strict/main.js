// A CommonJS module is non-strict code unless it says "use strict", so node runs this file with
// non-strict mode's rules, and a strict function and a class inside it with strict mode's.

// The words strict mode reserves are names here.
var yield = 1, static = 2, let = 3, implements = 4;
console.log("reserved words as names:", yield, static, let, implements);

// eval and arguments can be bound and assigned.
function binds(arguments) {
  var eval = arguments + 1;
  return eval;
}
console.log("eval and arguments bound:", binds(41));

// A plain call gets the global object as `this`, and a primitive gets its wrapper.
function plainThis() {
  return this === globalThis;
}
console.log("this is the global object:", plainThis());
console.log("this wraps a primitive:", typeof function () { return this; }.call(5));

// An assignment to an undeclared name makes a global property.
implicitGlobal = "made";
console.log("implicit global:", globalThis.implicitGlobal);

// A failed write is ignored and a failed delete gives false.
var frozen = Object.freeze({ kept: 1 });
frozen.kept = 2;
console.log("frozen write ignored:", frozen.kept);
console.log("delete of a fixed property:", delete Object.prototype);
console.log("delete of a global property:", delete globalThis.implicitGlobal, typeof implicitGlobal);
var declared = 1;
console.log("delete of a declared name:", delete declared, declared);

// A function expression's own name ignores an assignment.
var named = function self() {
  self = 1;
  return typeof self;
};
console.log("own name kept:", named());

// arguments.callee is the function.
function callee() {
  return arguments.callee === callee;
}
console.log("arguments.callee:", callee());

// `let` is a name, and a line break after it ends the statement.
if (false) let
console.log("let as a name:", let);

// A "use strict" function and a class are strict mode code.
function strict() {
  "use strict";
  return this;
}
console.log("strict this:", strict());
class Strict {
  static write() {
    try {
      Object.freeze({ kept: 1 }).kept = 2;
      return "no error";
    } catch (error) {
      return error.constructor.name;
    }
  }
}
console.log("class write:", Strict.write());

// A non-strict function with plain parameters may repeat a name, and the last one wins.
function repeated(a, b, a) {
  return [a, b];
}
console.log("repeated parameter:", repeated(1, 2, 3), repeated.length);

// Its arguments object is mapped: an index and its parameter are one value, until a delete, an
// accessor or a non-writable definition ends the mapping of that index.
function mapped(a, b) {
  arguments[0] = "written through arguments";
  b = "written to the parameter";
  const both = [a, arguments[1]];
  delete arguments[0];
  arguments[0] = "after the delete";
  Object.defineProperty(arguments, "1", { writable: false });
  b = "after the definition";
  return [...both, a, arguments[1], arguments.length];
}
console.log("mapped arguments:", mapped(1, 2));

// A default value makes the parameter list not simple, so the arguments object is not mapped.
function unmapped(a = 0) {
  arguments[0] = "only in arguments";
  return [a, arguments[0]];
}
console.log("unmapped arguments:", unmapped(1));

// A CommonJS module is a script, where `await` is a name outside an async function.
var await = "await as a name";
console.log({ await }.await);

// `arguments` is each function's own arguments object, past an outer `var arguments`, and
// `var arguments` in a function keeps the object.
function outer() {
  var arguments;
  return [arguments.length, (function () { return arguments.length; })(1, 2, 3)];
}
console.log("own arguments:", outer("a"));

// A function declaration with a parameter's name is the parameter's value from the start.
function shadowed(value) {
  return typeof value;
  function value() {}
}
console.log("function over a parameter:", shadowed(1));

// A `with` statement's body looks names up in its object first, unless Symbol.unscopables hides
// them, and a function it holds is called with the object as `this`.
var point = { x: 1, y: 2, sum: function () { return this.x + this.y; } };
var x = "outer x";
with (point) {
  x = 10;
  var y = 20;
  console.log("with reads and writes:", x, y, sum(), typeof z);
}
console.log("with left the outer names:", x, point.x, point.y);
var hidden = { x: "hidden", [Symbol.unscopables]: { x: true } };
with (hidden) { console.log("unscopables hide:", x); }
function closesOver() { with ({ value: "from the object" }) { return function () { return value; }; } }
console.log("a closure keeps the object:", closesOver()());
with ([1, 2, 3]) { console.log("an array's length:", length, typeof keys); }
try { with (null) {} } catch (error) { console.log("with null:", error.constructor.name); }
