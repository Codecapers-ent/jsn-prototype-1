// node:http2's compatibility API: createServer with a request listener gets
// Http2ServerRequest and Http2ServerResponse objects that work like node:http's, with
// setHeader, writeHead, write, end and trailers.
//
// The server and the client run in one process, and how their events interleave depends on
// when the system delivers the loopback data, which changes from run to run on macOS, for
// node too. So each end keeps its own log, in its own order, and both are printed at the end.
import http2 from 'node:http2';

const serverLog = [];
const clientLog = [];
const server = http2.createServer((req, res) => {
  serverLog.push(['request', req.method, req.url, req.httpVersion, req.authority.startsWith('127.0.0.1')]);
  serverLog.push(['instances', req instanceof http2.Http2ServerRequest, res instanceof http2.Http2ServerResponse]);
  res.setHeader('content-type', 'application/json');
  res.setHeader('x-list', ['a', 'b']);
  serverLog.push(['headers', JSON.stringify(res.getHeaders()), res.hasHeader('X-LIST'), res.getHeaderNames()]);
  res.removeHeader('x-list');
  res.addTrailers({ 'x-trailer': 'done' });
  res.writeHead(201, { 'x-extra': '1' });
  serverLog.push(['headersSent', res.headersSent, res.statusCode]);
  res.write('{"ok":');
  res.end('true}', () => serverLog.push(['response finished']));
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`);
  const req = client.request({ ':path': '/compat?x=1' });
  req.on('response', (headers) => {
    clientLog.push(['client response', headers[':status'], headers['content-type'], headers['x-extra'], headers['x-list']]);
  });
  req.on('trailers', (trailers) => clientLog.push(['client trailers', trailers['x-trailer']]));
  let body = '';
  req.setEncoding('utf8');
  req.on('data', (chunk) => { body += chunk; });
  req.on('end', () => {
    clientLog.push(['client body', body]);
    client.close();
    server.close(() => {
      for (const line of [...serverLog, ...clientLog]) {
        console.log(...line);
      }
    });
  });
  req.end();
});
