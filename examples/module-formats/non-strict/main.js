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
