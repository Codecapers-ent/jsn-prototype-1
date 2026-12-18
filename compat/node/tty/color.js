// Behaviour: tty colour depth
//
// getColorDepth and hasColors for environments that give each depth, and
// the cursor sequences a write stream writes.
//
import { WriteStream } from "node:tty"

const prototype = WriteStream.prototype
console.log(prototype.getColorDepth.call({}, { FORCE_COLOR: "3" }))
console.log(prototype.getColorDepth.call({}, { TERM: "xterm-256color" }))
console.log(prototype.getColorDepth.call({}, { TERM: "dumb" }))
console.log(prototype.hasColors.call({}, 16, { FORCE_COLOR: "1" }))
console.log(prototype.hasColors.call({}, { FORCE_COLOR: "2" }))
const written = []
const receiver = {
    write(text, callback) {
        written.push(JSON.stringify(text))
        return true
    },
}
console.log(prototype.cursorTo.call(receiver, 1, 2))
console.log(prototype.moveCursor.call(receiver, -1, 2))
console.log(prototype.clearLine.call(receiver, -1))
console.log(prototype.clearScreenDown.call(receiver))
console.log(written.join(" "))
