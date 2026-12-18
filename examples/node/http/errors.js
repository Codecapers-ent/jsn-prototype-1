// node:http errors: a refused connection and the argument checks a
// request makes before it opens a socket, printed as codes and messages.
import http from 'node:http';
import https from 'node:https';

const refused = http.get({ host: '127.0.0.1', port: 1, path: '/' }, () => {});
refused.on('error', (error) => {
  console.log(error.code, error.syscall, error.address, error.port);
  for (const make of [
    () => http.request({ protocol: 'https:', host: '127.0.0.1', port: 80 }),
    () => https.request({ protocol: 'http:', host: '127.0.0.1', port: 443 }),
    () => http.request({ host: '127.0.0.1', path: '/bad path' }),
    () => http.request({ host: '127.0.0.1', method: 'BAD METHOD' }),
    () => http.request({ host: 123 }),
    () => new http.Agent({ scheduling: 'bad' }),
    () => new http.Agent({ maxTotalSockets: 0 }),
  ]) {
    try {
      const req = make();
      req.on('error', () => {});
      req.destroy();
      console.log('no throw');
    } catch (error) {
      console.log(error.code, error.message);
    }
  }
});
