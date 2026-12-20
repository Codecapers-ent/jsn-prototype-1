// node:http2's compatibility API: createServer with a request listener gets
// Http2ServerRequest and Http2ServerResponse objects that work like node:http's, with
// setHeader, writeHead, write, end and trailers.
import http2 from 'node:http2';

const server = http2.createServer((req, res) => {
  console.log('request', req.method, req.url, req.httpVersion, req.authority.startsWith('127.0.0.1'));
  console.log('instances', req instanceof http2.Http2ServerRequest, res instanceof http2.Http2ServerResponse);
  res.setHeader('content-type', 'application/json');
  res.setHeader('x-list', ['a', 'b']);
  console.log('headers', JSON.stringify(res.getHeaders()), res.hasHeader('X-LIST'), res.getHeaderNames());
  res.removeHeader('x-list');
  res.addTrailers({ 'x-trailer': 'done' });
  res.writeHead(201, { 'x-extra': '1' });
  console.log('headersSent', res.headersSent, res.statusCode);
  res.write('{"ok":');
  res.end('true}', () => console.log('response finished'));
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`);
  const req = client.request({ ':path': '/compat?x=1' });
  req.on('response', (headers) => {
    console.log('client response', headers[':status'], headers['content-type'], headers['x-extra'], headers['x-list']);
  });
  req.on('trailers', (trailers) => console.log('client trailers', trailers['x-trailer']));
  let body = '';
  req.setEncoding('utf8');
  req.on('data', (chunk) => { body += chunk; });
  req.on('end', () => {
    console.log('client body', body);
    client.close();
    server.close();
  });
  req.end();
});
