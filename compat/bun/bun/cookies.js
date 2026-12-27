// Behaviour: Bun.Cookie and Bun.CookieMap
//
// Parses, changes and writes cookies.
//

const cookie = new Bun.Cookie("name", "value", {
  domain: "example.com", path: "/a", maxAge: 60, httpOnly: true, sameSite: "strict",
})
console.log(cookie.toString(), cookie.isExpired())
const parsed = Bun.Cookie.parse("a=b; Path=/; Secure; SameSite=Lax; Expires=Thu, 01 Jan 1970 00:00:00 GMT")
console.log(parsed.name, parsed.value, parsed.secure, parsed.sameSite, parsed.isExpired())
const map = new Bun.CookieMap("a=1; b=two%20words")
console.log(map.size, map.get("b"), map.has("c"))
map.set("c", "3")
map.delete("a")
console.log([...map].join(), JSON.stringify(map.toJSON()))
console.log(map.toSetCookieHeaders().join("\n"))
