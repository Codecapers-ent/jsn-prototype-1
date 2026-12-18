// Outgoing header handling on a server response that never reaches a
// socket: set, append, get, remove and the rendered names.
import http from 'node:http';

const req = new http.IncomingMessage(null);
req.method = 'GET';
req.httpVersionMajor = 1;
req.httpVersionMinor = 1;
const res = new http.ServerResponse(req);
res.setHeader('Content-Type', 'text/plain');
res.setHeader('x-list', ['a', 'b']);
res.appendHeader('x-list', 'c');
console.log(res.getHeader('content-type'));
console.log(res.getHeader('x-list').join(','));
console.log(res.getHeaderNames().join(','));
console.log(res.getRawHeaderNames().join(','));
console.log(res.hasHeader('x-list'), res.hasHeader('x-missing'));
res.removeHeader('x-list');
console.log(res.hasHeader('x-list'));
res.writeHead(200, { 'x-final': '1' });
console.log(res.statusCode, res.headersSent);
res.end('done');
