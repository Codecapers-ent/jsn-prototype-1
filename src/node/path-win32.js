//
// node:path/win32, the Windows half of node:path, the same object as path.win32.
//

import path from "node:path"

const { win32 } = path

export default win32
export const {
  resolve, normalize, isAbsolute, join, relative, toNamespacedPath, dirname, basename, extname,
  format, parse, matchesGlob, sep, delimiter, posix,
} = win32
export { win32 }
