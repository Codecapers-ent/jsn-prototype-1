// node:http2 request and response: a plain-text (h2c) server on an ephemeral loopback port
// reads a 200 KB request body and answers with a body, and a client session sends the
// request and reads the response. The server's 'session' and the client's 'connect' come from
// two sockets that become ready together, and node on macOS emits them in either order, so the
// example prints both once the response arrives, in a fixed order.
import http2 from 'node:http2';

const opened = {};
const server = http2.createServer();
server.on('session', (session) => { opened.server = ['server session', session.alpnProtocol, session.encrypted]; });
server.on('stream', (stream, headers) => {
  console.log('server stream', headers[':method'], headers[':path'], headers[':scheme'], stream.id);
  let size = 0;
  stream.on('data', (chunk) => { size += chunk.length; });
  stream.on('end', () => {
    stream.respond({ ':status': 200, 'content-type': 'text/plain', 'x-size': String(size) });
    stream.end(`received ${size} bytes`);
  });
  stream.on('close', () => console.log('server stream close', stream.rstCode));
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`);
  client.on('connect', () => { opened.client = ['client connect', client.alpnProtocol]; });
  const req = client.request({ ':method': 'POST', ':path': '/upload' });
  req.on('response', (headers, flags) => {
    console.log(...opened.server);
    console.log(...opened.client);
    console.log('response', headers[':status'], headers['content-type'], headers['x-size'], typeof flags);
  });
  req.setEncoding('utf8');
  let body = '';
  req.on('data', (chunk) => { body += chunk; });
  req.on('end', () => {
    console.log('body', body);
    client.close(() => console.log('client closed'));
    server.close(() => console.log('server closed'));
  });
  req.end(Buffer.alloc(200 * 1024, 'a'));
});
