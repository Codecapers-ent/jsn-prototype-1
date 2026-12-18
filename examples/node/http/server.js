// An HTTP server and client on the loopback interface: request line,
// headers, a chunked request body, trailers and a JSON response.
import http from 'node:http';

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on('data', (chunk) => chunks.push(chunk));
  req.on('end', () => {
    console.log(req.method, req.url, req.httpVersion);
    console.log(req.headers['x-test'], req.headers['content-type']);
    console.log(Buffer.concat(chunks).toString());
    console.log(req.trailers['x-checksum']);
    res.writeHead(201, { 'content-type': 'application/json', 'x-reply': 'yes' });
    res.end(JSON.stringify({ ok: true }));
  });
});

server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  const req = http.request(
    { host: '127.0.0.1', port, path: '/hello?name=jsn', method: 'POST',
      headers: { 'content-type': 'text/plain', 'x-test': 'one' } },
    (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => {
        console.log(res.statusCode, res.statusMessage, res.headers['x-reply']);
        console.log(Buffer.concat(chunks).toString());
        server.close(() => console.log('closed'));
      });
    },
  );
  req.write('hello ');
  req.addTrailers({ 'x-checksum': 'abc' });
  req.end('world');
});
