// Behaviour: path.posix
//
// Joins, normalizes, splits and resolves POSIX paths.
//

import path from "node:path"

const posix = path.posix
console.log(posix.join("/a/b", "../c", "./d.txt"), posix.normalize("/a//b/../c/"))
console.log(posix.basename("/x/y/file.tar.gz", ".gz"), posix.extname("file.tar.gz"))
console.log(posix.dirname("/x/y/z"), posix.isAbsolute("x/y"), posix.relative("/a/b/c", "/a/d"))
console.log(JSON.stringify(posix.parse("/home/u/file.txt")))
console.log(posix.format({ dir: "/tmp", base: "f.txt" }), posix.resolve("/root", "a", "../b"))
console.log(posix.sep, posix.delimiter)
