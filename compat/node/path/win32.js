// Behaviour: path.win32
//
// Joins and splits Windows paths on any platform.
//

import path from "node:path"

const win32 = path.win32
console.log(win32.join("C:\\a", "..", "b", "c.txt"), win32.basename("C:\\x\\y.js"))
console.log(win32.isAbsolute("C:\\x"), win32.parse("C:\\dir\\file.ext").root, win32.sep)
