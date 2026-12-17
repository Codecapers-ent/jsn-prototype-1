//
// The URL global: parsing into parts, resolving a relative URL against a base,
// editing parts through the setters, and the errors a bad URL gives.
//

const url = new URL("https://user:pw@example.com:8080/a/b?x=1&y=2#frag")
console.log(url.href)
console.log(url.origin, url.protocol, url.username, url.password)
console.log(url.host, url.hostname, url.port, url.pathname, url.search, url.hash)
console.log(new URL("../c?d", url).href)
console.log(new URL("https://EXAMPLE.com:443/a/../b").href)
console.log(new URL("file:///tmp/a b.txt").href)
console.log(new URL("data:text/plain,hello").href)
url.protocol = "http:"
url.port = ""
url.pathname = "/c d"
url.search = "?z=3"
url.hash = "#end"
console.log(url.href)
console.log(URL.canParse("https://example.com"), URL.canParse("::"))
console.log(URL.parse("https://example.com/a").pathname, URL.parse("::"))
try {
  new URL("::")
} catch (error) {
  console.log(error.constructor.name, error.code, error.message, error.input)
}
console.log(String(url), url.toJSON())
