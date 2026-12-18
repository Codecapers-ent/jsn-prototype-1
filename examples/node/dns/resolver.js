// The Resolver class: servers, options validation and cancellation,
// without asking a nameserver anything.
import dns from 'node:dns';

const resolver = new dns.Resolver();
console.log(Object.keys(resolver).join(','));
console.log(
  Object.getOwnPropertyNames(dns.Resolver.prototype).join(','),
);
resolver.setServers(['127.0.0.1', '[::1]:5353', '10.0.0.1:53']);
console.log(resolver.getServers().join(','));
resolver.setServers([]);
console.log(resolver.getServers().length);
try {
  resolver.setServers(['not-an-address']);
} catch (error) {
  console.log(error.name, error.code, error.message);
}
try {
  new dns.Resolver({ tries: 0 });
} catch (error) {
  console.log(error.name, error.code);
}
resolver.setLocalAddress('127.0.0.1', '::1');
try {
  resolver.setLocalAddress('bad');
} catch (error) {
  console.log(error.name, error.code, error.message);
}
resolver.resolve4('localhost', (error) => {
  console.log('cancelled', error.code, error.syscall, error.hostname);
});
resolver.cancel();
console.log('queued');
