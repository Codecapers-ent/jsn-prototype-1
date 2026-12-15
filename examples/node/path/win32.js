// Windows paths with node:path's win32 functions, which work the same on every platform: drives,
// UNC shares, both kinds of separator and reserved device names.

import path from "node:path"
import win32Module from "node:path/win32"

const { win32 } = path
console.log(win32Module === win32, win32.sep, win32.delimiter, win32.win32 === win32)

console.log(win32.join("C:\\a", "..", "b", "c.txt"), win32.join("//server", "share", "x"))
console.log(win32.join("a", "/b"), win32.join("", ""), win32.join("\\\\", "a"))
for (const value of ["C:\\x\\..\\y\\", "C:", "c:/a//b", "\\\\server\\share", "\\\\server\\share\\a\\..", "a\\b\\..\\..\\..", "CON:x", "/"]) {
  console.log("normalize", JSON.stringify(value), JSON.stringify(win32.normalize(value)))
}
for (const value of ["C:\\x\\y.js", "C:", "C:\\", "\\\\s\\sh\\a", "a/b\\c", "x"]) {
  console.log(JSON.stringify(value), win32.basename(value), win32.dirname(value), JSON.stringify(win32.extname(value)))
}
console.log(win32.isAbsolute("C:\\x"), win32.isAbsolute("C:x"), win32.isAbsolute("\\x"), win32.isAbsolute("//a"))
console.log(JSON.stringify(win32.parse("C:\\dir\\file.ext")))
console.log(JSON.stringify(win32.parse("\\\\server\\share\\dir\\f")))
console.log(JSON.stringify(win32.parse("C:")))
console.log(win32.format({ dir: "C:\\tmp", base: "f.txt" }), win32.format({ root: "C:\\", name: "n", ext: "e" }))
console.log(win32.resolve("C:\\a", "b", "..\\c"), win32.resolve("C:\\a", "D:\\b", "c"))
console.log(win32.resolve("\\\\server\\share\\a", "..\\b"))
console.log(win32.relative("C:\\a\\b\\c", "C:\\a\\d"), win32.relative("C:\\a", "D:\\b"), win32.relative("C:\\A\\b", "c:\\a\\B\\x"))
console.log(win32.toNamespacedPath("C:\\a\\b"), win32.toNamespacedPath("\\\\server\\share\\x"))
console.log(win32.matchesGlob("C:\\x\\y.js", "C:/x/*.js"), win32.basename("C:\\x\\y.js", ".js"))
