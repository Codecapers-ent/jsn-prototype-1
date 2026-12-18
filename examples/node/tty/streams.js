//
// ReadStream and WriteStream on the standard descriptors, the cursor
// methods writing their escape sequences, a subclass, and the errors a
// bad descriptor and a file descriptor give. The size readings print their
// type alone, because the size itself depends on how the program is run.
//

import { closeSync, mkdtempSync, openSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { isatty, ReadStream, WriteStream } from "node:tty"

const lines = []

function callbackResult(error) {
    if (error === null || error === undefined) {
        return "ok"
    }
    return error.code
}

let writeStream = null
try {
    writeStream = new WriteStream(1)
} catch (error) {
    lines.push("write stream " + error.name + " " + error.code)
}
if (writeStream !== null) {
writeStream.on("error", (error) => lines.push("write error " + error.code))
lines.push("write isTTY " + writeStream.isTTY)
lines.push("size types " + typeof writeStream.columns + " " + typeof writeStream.rows)
lines.push("window size length " + writeStream.getWindowSize().length)
lines.push("handle fd " + writeStream._handle.fd)

await new Promise((resolve) => {
    writeStream.write("written by WriteStream\n", (error) => {
        lines.push("write callback " + callbackResult(error))
        resolve()
    })
})
await new Promise((resolve) => {
    writeStream.cursorTo(2, 3, (error) => {
        lines.push("cursorTo callback " + callbackResult(error))
        resolve()
    })
})
writeStream.moveCursor(1, -1)
writeStream.clearLine(0)
writeStream.clearScreenDown()
lines.push("cursor methods done")

class SubWriteStream extends WriteStream {}
const sub = new SubWriteStream(1)
sub.on("error", (error) => lines.push("sub error " + error.code))
lines.push("subclass " + (sub instanceof SubWriteStream) + " " + (sub instanceof WriteStream))
sub.destroy()
writeStream.destroy()
}

let readStream = null
try {
    readStream = new ReadStream(0)
} catch (error) {
    lines.push("read stream " + error.name + " " + error.code)
}
if (readStream !== null) {
readStream.on("error", (error) => lines.push("read error " + error.code))
lines.push("read " + readStream.isTTY + " " + readStream.isRaw + " " + readStream.rawMode)
lines.push("setRawMode false " + (readStream.setRawMode(false) === readStream))
lines.push("read after " + readStream.isRaw + " " + readStream.rawMode)
try {
    readStream.setRawMode("cooked")
} catch (error) {
    lines.push("bad mode " + error.code + " " + error.message)
}
readStream.destroy()
}

for (const fd of [-1, 1.5, "0", null, undefined]) {
    try {
        new ReadStream(fd)
        lines.push("bad fd accepted " + String(fd))
    } catch (error) {
        lines.push("bad fd " + error.name + " " + error.code + " " + error.message)
    }
}

const folder = mkdtempSync(join(tmpdir(), "jsn-tty-"))
const file = join(folder, "plain.txt")
const fd = openSync(file, "w+")
lines.push("file isatty " + isatty(fd))
for (const StreamClass of [ReadStream, WriteStream]) {
    try {
        new StreamClass(fd)
        lines.push("file stream accepted " + StreamClass.name)
    } catch (error) {
        lines.push("file stream " + StreamClass.name + " " + error.name + " " +
            error.code + " " + error.message)
    }
}
closeSync(fd)
rmSync(folder, { recursive: true, force: true })

for (const count of [1, 2.5, "16"]) {
    try {
        WriteStream.prototype.hasColors.call({}, count, {})
        lines.push("bad count accepted " + String(count))
    } catch (error) {
        lines.push("bad count " + error.name + " " + error.code + " " + error.message)
    }
}

console.log(lines.join("\n"))
