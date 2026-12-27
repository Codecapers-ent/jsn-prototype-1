// Behaviour: what Bun adds to Headers, URLSearchParams, Blob and ReadableStream
//
// Calls members that Bun has and node does not.
//

const headers = new Headers([["a", "1"], ["set-cookie", "x=1"], ["set-cookie", "y=2"]])
console.log(JSON.stringify(headers.toJSON()), headers.count, headers.getAll("set-cookie").join())
console.log(JSON.stringify(new URLSearchParams("a=1&b=2&a=3").toJSON()))
const blob = new Blob(["{\"a\":1}"])
console.log((await blob.json()).a, (await blob.stream().json()).a)
console.log(await (await blob.stream().blob()).text(), (await blob.stream().bytes()).length)
const form = await new Blob(["a=1"], { type: "application/x-www-form-urlencoded" }).formData()
console.log(form.get("a"), crypto.timingSafeEqual(new Uint8Array([1]), new Uint8Array([1])))
