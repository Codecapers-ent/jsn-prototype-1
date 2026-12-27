// Behaviour: Bun.password, argon2 and bcrypt
//
// Hashes and verifies passwords, and verifies a hash made elsewhere.
//

const hash = await Bun.password.hash("secret", { algorithm: "argon2id", memoryCost: 8, timeCost: 1 })
console.log(hash.startsWith("$argon2id$v=19$m=8,t=1,p=1$"))
console.log(await Bun.password.verify("secret", hash), await Bun.password.verify("wrong", hash))
const bcrypt = Bun.password.hashSync("secret", { algorithm: "bcrypt", cost: 4 })
console.log(bcrypt.slice(0, 7), Bun.password.verifySync("secret", bcrypt),
  Bun.password.verifySync("no", bcrypt))
console.log(Bun.password.verifySync("U*U",
  "$2a$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW"))
await Bun.password.verify("a", "not a hash").catch(error =>
  console.log(error.constructor.name, error.code))
