// Response.formData over multipart/form-data: a FormData body read back through undici's
// parser, extended and quoted names, base64 parts, and each parse error's cause.

const form = new FormData(); form.append('f"x', "v\r\nw\rz\n"); form.append("file", new Blob(["data"], { type: "text/plain" }), "a.txt"); form.append("untyped", new Blob(["data"]))
const r = new Response(form); const ct = r.headers.get("content-type"); const buf = await r.arrayBuffer()
const back = await new Response(buf, { headers: { "content-type": ct } }).formData()
console.log([...back].map(([k, v]) => [k, typeof v === "string" ? JSON.stringify(v) : [v.name, v.type, v.size]]))
const h = { "content-type": "multipart/form-data; boundary=zzzzzzzzzzzzzzzzzzzzzzzzzzzz" }
const good = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name*=UTF-8''%C3%A9; filename=f.bin\r\nContent-Type: app/x \r\nContent-Transfer-Encoding: base64\r\nX-Other: ignored\r\n\r\naGk=\r\n--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name=plain\r\n\r\nvalue\r\n--zzzzzzzzzzzzzzzzzzzzzzzzzzzz--"
const p = await new Response(good, { headers: h }).formData(); console.log([...p].map(([k, v]) => [k, typeof v === "string" ? v : [v.name, v.type, v.size]]))
for (const body of ["nothing here", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzzXX", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Type: a\r\n\r\nbody\r\n--zzzzzzzzzzzzzzzzzzzzzzzzzzzz--", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: inline\r\n", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nBad Name: x\r\n", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name=\"a\r\n", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name*=latin1'en'x\r\n", "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nno end"]) {
  try { await new Response(body, { headers: h }).formData(); console.log("ok") } catch (e) { console.log(e.message, e.cause?.message) }
}
