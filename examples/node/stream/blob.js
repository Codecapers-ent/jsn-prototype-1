// Blob and File: parts, type normalisation, slice, text and bytes, stream and
// textStream, and object URLs through node:buffer.

import { Blob as BufferBlob, File as BufferFile, resolveObjectURL } from "node:buffer"

const lines = []
lines.push("same Blob " + (BufferBlob === Blob) + " " + (BufferFile === File))
const blob = new Blob(["hello ", new Uint8Array([119, 111, 114, 108, 100])], {
  type: "TEXT/Plain",
})
lines.push("blob " + blob.size + " " + blob.type)
lines.push("text " + await blob.text())
lines.push("bytes " + Array.from(await blob.bytes()).join(","))
lines.push("buffer " + (await blob.arrayBuffer()).byteLength)
const sliced = blob.slice(6, 11, "text/x")
lines.push("sliced " + sliced.size + " " + sliced.type + " " + await sliced.text())
lines.push("negative slice " + await blob.slice(-5).text())

for await (const chunk of blob.stream()) {
  lines.push("stream chunk " + chunk.byteLength)
}
for await (const chunk of blob.textStream()) {
  lines.push("text chunk " + chunk)
}

const file = new File(["data"], "notes.txt", { type: "text/plain", lastModified: 42 })
lines.push("file " + file.name + " " + file.size + " " + file.type + " " + file.lastModified + " " + (file instanceof Blob))

const url = URL.createObjectURL(blob)
lines.push("object url " + url.startsWith("blob:"))
lines.push("resolved " + resolveObjectURL(url).size + " " + (resolveObjectURL(url) === blob))
URL.revokeObjectURL(url)
lines.push("revoked " + resolveObjectURL(url))
console.log(lines.join("\n"))
