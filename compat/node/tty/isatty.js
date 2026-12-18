// Behaviour: tty isatty and stream classes
//
// isatty for values that name no terminal, the classes' prototype
// methods, and a file descriptor refusing a tty stream.
//
import { closeSync, mkdtempSync, openSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import tty, { isatty, ReadStream, WriteStream } from "node:tty"

console.log(Object.keys(tty).join(" "))
console.log(isatty(-1), isatty(1.5), isatty("0"), isatty(99))
console.log(Object.getOwnPropertyNames(ReadStream.prototype).join(" "))
console.log(Object.getOwnPropertyNames(WriteStream.prototype).join(" "))
const folder = mkdtempSync(join(tmpdir(), "jsn-tty-compat-"))
const fd = openSync(join(folder, "plain.txt"), "w+")
console.log(isatty(fd))
try {
    new WriteStream(fd)
} catch (error) {
    console.log(error.name, error.code)
}
closeSync(fd)
rmSync(folder, { recursive: true, force: true })
