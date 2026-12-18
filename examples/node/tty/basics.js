//
// The exports of node:tty, isatty for values that name no terminal, the
// prototype methods of the two stream classes, and the colour depth an
// environment gives.
//

import tty, { isatty, ReadStream, WriteStream } from "node:tty"
import ttyBare from "tty"

console.log(tty === ttyBare, isatty === tty.isatty, ReadStream === tty.ReadStream)
console.log(Object.keys(tty).join(" "))
console.log(Object.getPrototypeOf(tty) === null)
console.log(Object.keys(tty).map(name => typeof tty[name]).join(" "))
console.log(isatty.length, ReadStream.length, WriteStream.length)
console.log(isatty(-1), isatty(1.5), isatty("0"), isatty(null), isatty(undefined), isatty(99))
console.log(Object.getOwnPropertyNames(WriteStream.prototype).join(" "))
console.log(Object.getOwnPropertyNames(ReadStream.prototype).join(" "))
const writePrototype = WriteStream.prototype
console.log(writePrototype.getColorDepth.call({}, {}))
console.log(writePrototype.getColorDepth.call({}, { FORCE_COLOR: "3" }))
console.log(writePrototype.getColorDepth.call({}, { TERM: "xterm-256color" }))
console.log(writePrototype.getColorDepth.call({}, { TERM: "xterm" }))
console.log(writePrototype.hasColors.call({}, 2, {}), writePrototype.hasColors.call({}, 16, {}))
console.log(writePrototype.hasColors.call({}, 256, { FORCE_COLOR: "2" }))
console.log(writePrototype.getColorDepth.call({}, { CI: "true", GITHUB_ACTIONS: "true" }))
console.log(writePrototype.getColorDepth.call({}, { TERM: "dumb", COLORTERM: "truecolor" }))
console.log(writePrototype.hasColors.call({}, { FORCE_COLOR: "3" }))
const receiver = {}
console.log(ReadStream.prototype.setRawMode.call(receiver, true) === receiver)
console.log(receiver.isRaw, receiver.rawMode)
console.log(WriteStream.prototype.getWindowSize.call({ columns: 80, rows: 24 }).join("x"))
