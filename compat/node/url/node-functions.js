// Behaviour: node:url
//
// Converts between file paths and file URLs, and formats a URL.
//

import { fileURLToPath, pathToFileURL, format } from "node:url"

console.log(pathToFileURL("/tmp/a b.txt").href, fileURLToPath("file:///tmp/a%20b.txt"))
console.log(format(new URL("https://example.com/a?b#c"), { fragment: false, search: false }))
