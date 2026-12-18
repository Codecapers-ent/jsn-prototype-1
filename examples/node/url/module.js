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
