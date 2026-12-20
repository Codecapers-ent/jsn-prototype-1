// Response: the constructor with each kind of body, the getters, every body conversion,
// clone, Response.json, Response.redirect and Response.error, util.inspect's view, and the
// errors undici gives.

const show = async (r) => console.log(r.status, r.statusText, r.ok, r.type, JSON.stringify(r.url), r.redirected, r.bodyUsed, [...r.headers])
const r1 = new Response("hello", { status: 201, statusText: "Made", headers: { "X-A": "1" } })
await show(r1); console.log(await r1.text(), r1.bodyUsed)
try { await r1.text() } catch (e) { console.log(e.name, e.message) }
const r2 = new Response(new Uint8Array([104, 105])); console.log(await r2.arrayBuffer(), [...r2.headers])
const r4 = Response.json({ a: [1, 2] }, { status: 202 }); await show(r4); console.log(await r4.json())
const r5 = Response.redirect("http://example.com/x#frag", 301); await show(r5)
const r6 = Response.error(); await show(r6)
const r7 = new Response(new URLSearchParams("a=1&b=2")); console.log([...r7.headers], await r7.text())
const r8 = new Response("x=1&y=2", { headers: { "content-type": "application/x-www-form-urlencoded" } }); console.log([...(await r8.formData())])
const fd = new FormData(); fd.append("f", "v\r\nw"); fd.append("g", "second")
const r9 = new Response(fd); const ct = r9.headers.get("content-type"); console.log(ct.replace(/\d+$/, "N"))
const r9b = new Response(await r9.arrayBuffer(), { headers: { "content-type": ct } }); const back = await r9b.formData(); console.log([...back].map(([k, v]) => [k, typeof v === "string" ? v : [v.name, v.type, v.size]]))
const r10 = new Response("abc"); const c = r10.clone(); console.log(await r10.text(), await c.text())
const r11 = new Response("\ufeffbom"); console.log(JSON.stringify(await r11.text()))
const r12 = new Response("z"); console.log(await r12.bytes())
const r13 = new Response(null); console.log(r13.body, await r13.text())
const r14 = new Response("s"); console.log(r14.body instanceof ReadableStream, Object.prototype.toString.call(r14))
console.log(new Response("k", { status: 200 }))
for (const bad of [() => new Response("x", { status: 99 }), () => new Response("x", { status: 204 }), () => new Response(null, 5), () => new Response("x", { statusText: "a\nb" }), () => Response.redirect("http://a", 200), () => Response.redirect("::bad"), () => Response.json(), () => Response.json(undefined), () => Response(), () => Object.getOwnPropertyDescriptor(Response.prototype, "status").get.call({})]) {
  try { bad(); console.log("no throw") } catch (e) { console.log(e.name, e.message, e.cause?.message ?? "") }
}
console.log(Object.keys(Response.prototype), Object.keys(Response))
const r15 = new Response("x", { headers: { "content-type": "text/plain" } }); try { await r15.formData() } catch (e) { console.log(e.name, e.message) }
const r16 = new Response("{bad"); try { await r16.json() } catch (e) { console.log(e.name) }
