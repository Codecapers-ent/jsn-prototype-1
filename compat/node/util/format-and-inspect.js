// Behaviour: util.format and util.inspect
//
// Formats strings with placeholders and inspects values as console.log does.
//

import util from "node:util"

console.log(util.format("%s is %d years and %i%% %j", "Ada", 36.5, 99.9, { a: 1 }))
console.log(util.inspect({ a: [1, 2, { b: new Map([[1, 2]]) }], s: "x" }, { depth: 0 }))
console.log(util.inspect("text", { colors: false }), util.isDeepStrictEqual({ a: [1] }, { a: [1] }))
console.log(util.types.isPromise(Promise.resolve()), util.types.isRegExp(/x/))
