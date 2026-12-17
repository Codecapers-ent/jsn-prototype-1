//
// The node:url module: the classes it exports, domain conversion, file paths and
// file URLs, format and urlToHttpOptions.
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
console.log(pathToFileURL("/tmp/a b.txt").href)
console.log(fileURLToPath("file:///tmp/a%20b.txt"))
console.log(format(new URL("https://user:pw@example.com/a?b#c"), { auth: false, fragment: false }))
const options = urlToHttpOptions(new URL("https://user:pw@example.com:8080/a?b"))
console.log(options.protocol, options.hostname, options.port, options.path, options.auth)
try {
  fileURLToPath("https://example.com/a")
} catch (error) {
  console.log(error.code, error.message)
}
