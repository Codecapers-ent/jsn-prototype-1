//
// node:fs itself: its export names in order, their kinds and
// lengths, the constants, and the classes it gives.
//

import fs, { readFileSync, constants, Stats, Dirent } from "node:fs"
import fsBare from "fs"

console.log(fs === fsBare, readFileSync === fs.readFileSync, constants === fs.constants)
const names = Object.keys(fs).filter(name => name !== "exists")
console.log(names.join(" "))
console.log(names.map(name => typeof fs[name]).join(" "))
console.log(Object.keys(fs.promises).join(" "))
console.log(fs.constants.F_OK, fs.constants.R_OK, fs.constants.S_IFREG, fs.constants.COPYFILE_EXCL)
console.log(typeof Stats, typeof Dirent, typeof fs.Dir, typeof fs.Utf8Stream)
console.log(fs.ReadStream === fs.FileReadStream, fs.WriteStream === fs.FileWriteStream)
console.log(typeof fs.realpath.native, typeof fs.realpathSync.native)
