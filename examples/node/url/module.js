//
// The node:url module: the classes it exports, domain conversion, file paths and
// file URLs, format and urlToHttpOptions. A file path and its file URL hold the
// working folder, which belongs to the machine the program runs on, and Windows
// writes the path with backslashes and a drive letter, so the example prints
// what stays the same on every system: the protocol, the encoded name at the
// end of the URL and the decoded name at the end of the path back from it.
//

import url, {
  URL as ModuleURL,
  domainToASCII,
  domainToUnicode,
  fileURLToPath,
  pathToFileURL,
  format,
  urlToHttpOptions,
} from "node:url"

console.log(ModuleURL === URL, typeof url.format, typeof url.domainToASCII)
console.log(domainToASCII("münchen.de"), domainToUnicode("xn--mnchen-3ya.de"))
const fileUrl = pathToFileURL(process.cwd() + "/a b.txt")
console.log(fileUrl.protocol, fileUrl.href.endsWith("/a%20b.txt"))
console.log(fileURLToPath(fileUrl).endsWith("a b.txt"))
console.log(format(new URL("https://user:pw@example.com/a?b#c"), { auth: false, fragment: false }))
const options = urlToHttpOptions(new URL("https://user:pw@example.com:8080/a?b"))
console.log(options.protocol, options.hostname, options.port, options.path, options.auth)
try {
  fileURLToPath("https://example.com/a")
} catch (error) {
  console.log(error.code, error.message)
}

// Escapes that are not UTF-8 are malformed to fileURLToPath, and bytes to fileURLToPathBuffer. An
// error about the path has the URL object as its input.
const windows = { windows: true }
for (const [name, options] of [["file:///a/%E0%A4%A", { windows: false }], ["file:///C:/%zz", windows], ["file:///a", windows], ["file://h/a%5cb", windows]]) {
  try {
    console.log(fileURLToPath(name, options))
  } catch (error) {
    console.log(error.name, error.code, error.message, error.input instanceof URL, Object.keys(error))
  }
}
console.log(url.fileURLToPathBuffer("file:///C:/%E9%zz", windows).toString("latin1"))
console.log(fileURLToPath("file://xn--mnchen-3ya.de/a%20b", windows))
