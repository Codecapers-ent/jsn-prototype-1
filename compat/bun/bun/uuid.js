// Behaviour: Bun.randomUUIDv7 and Bun.randomUUIDv5
//
// Checks a version 7 id's time and form, and a version 5 id's value.
//

const id = Bun.randomUUIDv7("hex", 1700000000000)
console.log(/^018bcfe5-6800-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id))
console.log(Bun.randomUUIDv7("buffer").length)
console.log(Bun.randomUUIDv5("www.example.com", "dns"),
  Bun.randomUUIDv5("a", "6ba7b811-9dad-11d1-80b4-00c04fd430c8"))
