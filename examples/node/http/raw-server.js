// A raw TCP client against an HTTP server: the request is written as
// text, and the response head is printed without its Date line, which
// changes every run.
import http from 'node:http';
import net from 'node:net';

const server = http.createServer((req, res) => {
  console.log(req.method, req.url, req.headers['x-raw']);
  res.writeHead(200, { 'content-type': 'text/plain', 'content-length': '2' });
  res.end('ok');
});
server.listen(0, '127.0.0.1', () => {
  const socket = net.createConnection(server.address().port, '127.0.0.1', () => {
    socket.end('GET /raw HTTP/1.1\r\nHost: example\r\nX-Raw: yes\r\nConnection: close\r\n\r\n');
  });
  let text = '';
  socket.on('data', (chunk) => { text += chunk; });
  socket.on('end', () => {
    for (const line of text.split('\r\n')) {
      if (!line.startsWith('Date:')) {
        console.log(line);
      }
    }
    server.close(() => console.log('closed'));
  });
});
