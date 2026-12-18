// dns argument validation: the errors node throws before any query runs.
import dns from 'node:dns';

function attempt(label, run) {
  try {
    run();
    console.log(label, 'no throw');
  } catch (error) {
    console.log(label, error.name, error.code);
  }
}

attempt('lookup family', () => dns.lookup('localhost', { family: 5 }, () => {}));
attempt('lookup hints', () => dns.lookup('localhost', { hints: 999 }, () => {}));
attempt('lookup callback', () => dns.lookup('localhost'));
attempt('lookupService address', () => dns.lookupService('bad', 80, () => {}));
attempt('lookupService port', () => dns.lookupService('127.0.0.1', 70000, () => {}));
attempt('resolve rrtype', () => dns.resolve('localhost', 'BOGUS', () => {}));
attempt('resolve4 name', () => dns.resolve4(5, () => {}));
attempt('reverse', () => dns.reverse('bad', () => {}));
attempt('setServers', () => dns.setServers('127.0.0.1'));
