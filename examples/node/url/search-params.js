//
// URLSearchParams: the constructor forms, reading and editing pairs, sorting,
// iteration, and its link to a URL's query.
//

const params = new URLSearchParams("a=1&b&a=2&c=a+b")
console.log(params.toString(), params.size)
console.log(params.get("a"), params.getAll("a").join(","), params.get("missing"))
console.log(params.has("b"), params.has("a", "2"), params.has("a", "9"))
params.append("d", "x y")
params.set("a", "9")
params.delete("b")
console.log(params.toString())
console.log([...params.keys()].join(","), [...params.values()].join(","))
console.log([...params].map(([name, value]) => name + "=" + value).join("&"))
const fromRecord = new URLSearchParams({ a: "1", b: "two" })
console.log(fromRecord.toString())
const fromPairs = new URLSearchParams([["x", "1"], ["y", "2"]])
fromPairs.sort()
console.log(fromPairs.toString())
const url = new URL("https://example.com/?a=1")
url.searchParams.append("b", "2")
console.log(url.href)
url.search = "?c=3"
console.log([...url.searchParams.keys()].join(","), url.search)
