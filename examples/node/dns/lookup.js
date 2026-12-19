// dns.lookup and dns.lookupService with numeric addresses and localhost,
// which resolve the same way without a network. Each call starts in the
// previous callback, because node runs these on its thread pool and the
// completion order of concurrent calls is not defined.
import dns from 'node:dns';

dns.lookup('127.0.0.1', (error, address, family) => {
  console.log('numeric', error, address, family);
  dns.lookup('::1', { all: true }, (error2, addresses) => {
    console.log('numeric all', error2, JSON.stringify(addresses));
    dns.lookup('localhost', { family: 4 }, (error3, address3, family3) => {
      console.log('localhost4', error3 === null, address3, family3);
      dns.lookupService('127.0.0.1', 80, (error4, hostname, service) => {
        console.log('service', error4 === null, hostname, service);
      });
    });
  });
});
