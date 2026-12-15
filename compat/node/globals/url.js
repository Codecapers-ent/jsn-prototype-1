// Behaviour: URL and URLSearchParams
//
// Parses a URL into its parts, resolves a relative one and edits its query.
//

const url = new URL("https://user:pw@example.com:8080/a/b?x=1&y=2#frag")
console.log(url.protocol, url.username, url.host, url.pathname, url.search, url.hash)
console.log(new URL("../c?d", url).href)
url.searchParams.append("z", "3 4")
url.searchParams.delete("x")
console.log(url.search, [...url.searchParams.keys()].join(","))
console.log(new URLSearchParams({ a: "1", b: "two" }).toString())
