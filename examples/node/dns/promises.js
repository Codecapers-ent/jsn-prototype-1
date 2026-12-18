// node:dns/promises lookup and lookupService with numeric addresses.
import { lookup, lookupService } from 'node:dns/promises';

const one = await lookup('127.0.0.1');
console.log(JSON.stringify(one));
const all = await lookup('::1', { all: true });
console.log(JSON.stringify(all));
const local = await lookup('localhost', { family: 6 });
console.log(local.address, local.family);
const service = await lookupService('127.0.0.1', 443);
console.log(service.hostname, service.service);
try {
  await lookup('');
} catch (error) {
  console.log(error.name, error.code);
}
