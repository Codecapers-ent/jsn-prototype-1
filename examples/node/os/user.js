//
// userInfo, homedir, tmpdir and hostname from node:os, printed as what stays the same on every
// system: key order, types, and the buffer form of the encoding option. No name or path of the
// machine is printed. On Windows the uid and gid are -1 and the shell is null.
//

import os from "node:os"

const user = os.userInfo()
console.log(Object.keys(user).join(","))
console.log(Object.getPrototypeOf(user))
console.log(Number.isInteger(user.uid), user.uid >= -1, Number.isInteger(user.gid), user.gid >= -1)
console.log(typeof user.username, user.username.length > 0, typeof user.homedir, user.homedir.length > 0)
console.log(user.shell === null || (typeof user.shell === "string" && user.shell.length > 0))
console.log((os.platform() === "win32") === (user.uid === -1 && user.gid === -1 && user.shell === null))
console.log(os.userInfo({}).username === user.username, os.userInfo({ encoding: "utf8" }).username === user.username)

const buffered = os.userInfo({ encoding: "buffer" })
console.log(Object.keys(buffered).join(","))
console.log(Buffer.isBuffer(buffered.username), buffered.username.toString() === user.username)
console.log(Buffer.isBuffer(buffered.homedir), buffered.homedir.toString() === user.homedir)
console.log(buffered.shell === null || (Buffer.isBuffer(buffered.shell) && buffered.shell.toString() === user.shell))
console.log(buffered.uid === user.uid, buffered.gid === user.gid)
console.log(os.userInfo({ encoding: "hex" }).username === Buffer.from(user.username).toString("hex"))

console.log(typeof os.homedir(), os.homedir().length > 0)
console.log(typeof os.tmpdir(), os.tmpdir().length > 0)
console.log(os.tmpdir() === "/" || (!os.tmpdir().endsWith("/") && !os.tmpdir().endsWith("\\")))
console.log(typeof os.hostname(), os.hostname().length > 0, !/\s/.test(os.hostname()))
