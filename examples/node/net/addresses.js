import net from "node:net";

console.log(net.isIP("127.0.0.1"), net.isIP("::1"), net.isIP("example.com"));
console.log(net.isIPv4("10.0.0.1"), net.isIPv6("2001:db8::1"));
const address = new net.SocketAddress({ address: "::1", port: 8080, family: "ipv6" });
console.log(address.address, address.port, address.family, address.flowlabel);
console.log(JSON.stringify(address.toJSON()));
const defaults = new net.SocketAddress();
console.log(defaults.address, defaults.port, defaults.family);
const list = new net.BlockList();
list.addAddress("127.0.0.1");
list.addRange("10.0.0.1", "10.0.0.9");
list.addSubnet("192.168.0.0", 16);
list.addAddress("::1", "ipv6");
console.log(list.size, list.check("127.0.0.1"), list.check("10.0.0.5"));
console.log(list.check("192.168.1.2"), list.check("8.8.8.8"), list.check("::1", "ipv6"));
// node keeps single addresses in a hash map, so their order differs between systems;
// sorted, the rules read the same everywhere.
for (const rule of [...list.rules].sort()) {
  console.log(rule);
}
console.log(net.getDefaultAutoSelectFamily(), net.getDefaultAutoSelectFamilyAttemptTimeout());
