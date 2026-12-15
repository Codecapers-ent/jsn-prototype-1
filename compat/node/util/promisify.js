// Behaviour: util.promisify and util.callbackify
//
// Turns a callback function into one that returns a promise, and back.
//

import util from "node:util"

function later(value, callback) {
  setTimeout(() => callback(null, value * 2), 1)
}
console.log(await util.promisify(later)(21))
const callbackStyle = util.callbackify(async value => value + 1)
callbackStyle(1, (error, result) => console.log(error, result))
