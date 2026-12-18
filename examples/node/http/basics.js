// node:http basics: METHODS, STATUS_CODES, header validation and the
// module surface, printed as values that stay the same on every system.
import http from 'node:http';

console.log(http.METHODS.length, http.METHODS[0], http.METHODS.includes('GET'));
console.log(Object.keys(http.STATUS_CODES).length, http.STATUS_CODES[200], http.STATUS_CODES[404]);
console.log(http.maxHeaderSize);
console.log(http.isValidHeaderName('x-test'), http.isValidHeaderName('bad name'));
console.log(http.isValidHeaderValue('fine'), http.isValidHeaderValue('bad\nvalue'));
try {
  http.validateHeaderName('bad name');
} catch (error) {
  console.log(error.code, error.message);
}
try {
  http.validateHeaderValue('x-test', 'bad\nvalue');
} catch (error) {
  console.log(error.code, error.message);
}
console.log(typeof http.createServer, typeof http.request, typeof http.get);
console.log(http.globalAgent.protocol, http.globalAgent.defaultPort, http.globalAgent.keepAlive);
const agent = new http.Agent({ keepAlive: true, maxSockets: 4 });
console.log(agent.keepAlive, agent.maxSockets, agent.getName({ host: 'example.com', port: 8080 }));
agent.destroy();
