// Behaviour: Bun.CSRF, making and verifying a token
//
// Verifies a token with the right and the wrong secret, and once it has expired.
//

const token = Bun.CSRF.generate("secret", { encoding: "hex", expiresIn: 60000 })
console.log(/^[0-9a-f]+$/.test(token), Bun.CSRF.verify(token, { secret: "secret", encoding: "hex" }))
console.log(Bun.CSRF.verify(token, { secret: "other", encoding: "hex" }))
const short = Bun.CSRF.generate("secret", { expiresIn: 1 })
await Bun.sleep(10)
console.log(Bun.CSRF.verify(short, { secret: "secret" }))
