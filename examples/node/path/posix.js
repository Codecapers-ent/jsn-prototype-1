// POSIX paths with node:path's posix functions: joining, normalizing, splitting and resolving,
// with the odd inputs node handles in its own way.

import path from "node:path"
import { posix } from "path"
import * as posixModule from "node:path/posix"

console.log(path.posix === posix, posixModule.default === posix, posixModule.join === posix.join)
console.log(posix.sep, posix.delimiter)

const joins = [
  ["/a/b", "../c", "./d.txt"],
  ["a", "", "b"],
  [],
  ["", ""],
  ["/", "..", ".."],
  ["a/", "/b/", "c//"],
]
for (const parts of joins) {
  console.log("join", JSON.stringify(parts), JSON.stringify(posix.join(...parts)))
}

for (const value of ["/a//b/../c/", "", ".", "./", "a/../..", "../a/./b", "//x", "/..", "a/b/"]) {
  console.log("normalize", JSON.stringify(value), JSON.stringify(posix.normalize(value)))
}

for (const value of ["/x/y/z", "/x", "/", "x", "", "//a", "a/b/", "/a/b//"]) {
  console.log("dirname", JSON.stringify(value), JSON.stringify(posix.dirname(value)))
}

console.log(posix.basename("/x/y/file.tar.gz"), posix.basename("/x/y/file.tar.gz", ".gz"))
console.log(posix.basename("/x/y/"), posix.basename("file.js", "file.js"), posix.basename("a.b", ".b"))
for (const value of ["file.tar.gz", ".bashrc", "a.", "a..", "/a.b/c", "..", "x/.y.z", ""]) {
  console.log("extname", JSON.stringify(value), JSON.stringify(posix.extname(value)))
}

console.log(JSON.stringify(posix.parse("/home/u/file.txt")))
console.log(JSON.stringify(posix.parse("relative/.hidden")))
console.log(JSON.stringify(posix.parse("/")))
console.log(JSON.stringify(posix.parse("")))
console.log(posix.format({ dir: "/tmp", base: "f.txt" }), posix.format({ root: "/", name: "n", ext: "e" }))
console.log(posix.format({ root: "/x/", dir: "/x/", base: "y" }), posix.format({ name: "a", ext: ".b" }))

console.log(posix.isAbsolute("x/y"), posix.isAbsolute("/x"), posix.isAbsolute(""))
console.log(posix.resolve("/root", "a", "../b"), posix.resolve("/a", "/b", "c"))
console.log(posix.relative("/a/b/c", "/a/d"), posix.relative("/a", "/a/b/c"), JSON.stringify(posix.relative("/a", "/a")))
console.log(posix.relative("/a/b", "/"), posix.relative("/", "/x"), posix.relative("/ab", "/a"))
console.log(posix.toNamespacedPath("/a/b"), posix.matchesGlob("/x/y.js", "/x/*.js"), posix.matchesGlob("/x/y/z.js", "/x/*.js"))
console.log(posix.matchesGlob("a/b/c.ts", "a/**/*.ts"), posix.matchesGlob("a.md", "*.{md,txt}"), posix.matchesGlob("b", "[abc]"))

try {
  posix.join("a", 1)
} catch (error) {
  console.log(error.name, error.code, error.message)
}
try {
  posix.parse(null)
} catch (error) {
  console.log(error.name, error.code, error.message)
}
