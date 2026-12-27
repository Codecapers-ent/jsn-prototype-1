// Behaviour: Bun.fileURLToPath, pathToFileURL, resolveSync, resolve and which
//
// Converts paths, resolves a module and finds a command.
//

console.log(Bun.pathToFileURL("/a b/#c").href, Bun.fileURLToPath("file:///a%20b"))
console.log(Bun.resolveSync("./uuid.js", import.meta.dir) === import.meta.dir + "/uuid.js")
console.log(await Bun.resolve("./uuid.js", import.meta.dir) === import.meta.dir + "/uuid.js")
try {
  Bun.resolveSync("./none.js", import.meta.dir)
} catch (error) {
  console.log(error.name, error.code)
}
console.log(Bun.which("sh") !== null, Bun.which("jsn-no-such-command"))
