// dns.lookup and dns.lookupService with numeric addresses and localhost,
// which resolve the same way without a network.
import dns from 'node:dns';

dns.lookup('127.0.0.1', (error, address, family) => {
  console.log('numeric', error, address, family);
});
dns.lookup('::1', { all: true }, (error, addresses) => {
  console.log('numeric all', error, JSON.stringify(addresses));
});
dns.lookup('localhost', { family: 4 }, (error, address, family) => {
  console.log('localhost4', error === null, address, family);
});
dns.lookupService('127.0.0.1', 80, (error, hostname, service) => {
  console.log('service', error === null, hostname, service);
});
