//
// URLPattern: matching a URL against component patterns, the groups a match gives,
// and a pattern built from a string with a base.
//

const pattern = new URLPattern({ pathname: "/books/:id" })
console.log(pattern.pathname, pattern.test("https://example.com/books/42"))
console.log(pattern.exec("https://example.com/books/42").pathname.groups.id)
console.log(pattern.exec("https://example.com/authors/42"))
const host = new URLPattern("https://*.example.com/*")
console.log(host.protocol, host.hostname, host.pathname)
console.log(host.test("https://api.example.com/items"), host.test("https://example.com/items"))
const relative = new URLPattern("/a/:name", "https://example.com/base/")
console.log(relative.href === undefined, relative.hostname, relative.pathname)
console.log(JSON.stringify(relative.exec("https://example.com/a/x").pathname.groups))
console.log(new URLPattern({ pathname: "/a/:id(\\d+)" }).hasRegExpGroups)
