// Behaviour: fetch, Response and Blob
//
// Reads a data: URL with fetch, and builds a Response from a Blob.
//

const response = await fetch("data:text/plain;base64,aGVsbG8gZmV0Y2g=")
console.log(response.status, response.headers.get("content-type"), await response.text())
const blob = new Blob(["a", "bc"], { type: "text/plain" })
console.log(blob.size, await new Response(blob).text())
