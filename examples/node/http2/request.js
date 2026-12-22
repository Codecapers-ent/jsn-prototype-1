// node:http2 request and response: a plain-text (h2c) server on an ephemeral loopback port
// reads a 200 KB request body and answers with a body, and a client session sends the
// request and reads the response.
//
// The server and the client run in one process, and how their events interleave depends on
// when the system delivers the loopback connect and data, which changes from run to run on
// macOS, for node too: node prints the client's 'connect' before or after the server's
// 'session' from one run to the next. So each end keeps its own log, in its own order, and
// both are printed at the end.
import http2 from 'node:http2';

const serverLog = [];
const clientLog = [];
const server = http2.createServer();
server.on('session', (session) => serverLog.push(['server session', session.alpnProtocol, session.encrypted]));
server.on('stream', (stream, headers) => {
  serverLog.push(['server stream', headers[':method'], headers[':path'], headers[':scheme'], stream.id]);
  let size = 0;
  stream.on('data', (chunk) => { size += chunk.length; });
  stream.on('end', () => {
    stream.respond({ ':status': 200, 'content-type': 'text/plain', 'x-size': String(size) });
    stream.end(`received ${size} bytes`);
  });
  stream.on('close', () => serverLog.push(['server stream close', stream.rstCode]));
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`);
  client.on('connect', () => clientLog.push(['client connect', client.alpnProtocol]));
  const req = client.request({ ':method': 'POST', ':path': '/upload' });
  req.on('response', (headers, flags) => {
    clientLog.push(['response', headers[':status'], headers['content-type'], headers['x-size'], typeof flags]);
  });
  req.setEncoding('utf8');
  let body = '';
  req.on('data', (chunk) => { body += chunk; });
  req.on('end', () => {
    clientLog.push(['body', body]);
    client.close(() => {
      clientLog.push(['client closed']);
      server.close(() => {
        for (const line of [...serverLog, ...clientLog, ['server closed']]) {
          console.log(...line);
        }
      });
    });
  });
  req.end(Buffer.alloc(200 * 1024, 'a'));
});
