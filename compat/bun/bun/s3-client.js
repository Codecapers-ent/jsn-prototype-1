// Behaviour: Bun.S3Client, signing and requests
//
// Presigns a URL, and reads, writes and deletes through a small server of its own.
//

const requests = []
const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  async fetch(request) {
    requests.push(request.method + " " + new URL(request.url).pathname + " " +
      /Credential=key/.test(request.headers.get("authorization")) + " " + await request.text())
    return request.method === "GET" ? new Response("stored") :
      new Response(null, { headers: { etag: "\"1\"" } })
  },
})
const client = new Bun.S3Client({
  accessKeyId: "key", secretAccessKey: "secret", bucket: "bucket", region: "us-east-1",
  endpoint: server.url.origin,
})
const url = new URL(client.presign("a.txt", { expiresIn: 60, method: "PUT" }))
console.log(url.pathname, url.searchParams.get("X-Amz-Expires"),
  url.searchParams.get("X-Amz-Signature").length)
console.log(await client.file("a.txt").text())
console.log(await client.write("b.txt", "data"))
await client.delete("a.txt")
console.log(requests.join("\n"))
await server.stop(true)
