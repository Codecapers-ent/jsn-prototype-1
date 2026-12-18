// node:dns basics: constants, error codes, result order and the module
// surface, printed in a form that is the same on every system.
import dns from 'node:dns';
import promises from 'node:dns/promises';

console.log(dns.ADDRCONFIG, dns.ALL, dns.V4MAPPED);
console.log(dns.NODATA, dns.NOTFOUND, dns.TIMEOUT, dns.CANCELLED);
console.log(Object.keys(dns).join(','));
console.log(Object.keys(promises).join(','));
console.log(dns.promises === promises);
console.log(typeof dns.lookup, dns.lookup.length, dns.lookup.name);
console.log(typeof dns.resolve4, dns.resolve4.length, dns.resolve4.name);
console.log(typeof dns.Resolver, dns.Resolver.length);
console.log(dns.getDefaultResultOrder());
dns.setDefaultResultOrder('ipv4first');
console.log(dns.getDefaultResultOrder());
dns.setDefaultResultOrder('verbatim');
console.log(dns.getDefaultResultOrder());
try {
  dns.setDefaultResultOrder('sideways');
} catch (error) {
  console.log(error.name, error.code);
}
