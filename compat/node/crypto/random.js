// Behaviour: crypto random values
//
// Makes random bytes, integers and UUIDs of the right shape.
//

import crypto from "node:crypto"

console.log(crypto.randomBytes(16).length, crypto.randomInt(5, 6))
console.log(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  .test(crypto.randomUUID()))
const array = crypto.getRandomValues(new Uint32Array(4))
console.log(array.length, crypto.timingSafeEqual(Buffer.from("ab"), Buffer.from("ab")))
