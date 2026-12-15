// Behaviour: TextEncoder, TextDecoder, atob and btoa
//
// Encodes and decodes UTF-8 and base64 with the web globals node gives.
//

const bytes = new TextEncoder().encode("héllo €")
console.log(bytes.length, Array.from(bytes.slice(0, 3)).join(","))
console.log(new TextDecoder().decode(bytes))
console.log(btoa("hello"), atob("aGVsbG8="))
