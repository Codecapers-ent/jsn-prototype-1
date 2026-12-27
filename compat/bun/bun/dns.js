// Behaviour: Bun.dns, looking up an address
//
// Looks up an address that needs no network.
//

const [found] = await Bun.dns.lookup("127.0.0.1")
console.log(found.address, found.family)
console.log(Object.keys(Bun.dns.getCacheStats()).sort().join())
