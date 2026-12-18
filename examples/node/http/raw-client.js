// An HTTP client against a raw TCP server: an informational response, a
// chunked body with trailers, and a second response delimited by close.
import http from 'node:http';
import net from 'node:net';

let count = 0;
const server = net.createServer((socket) => {
  count += 1;
  const mine = count;
  let text = '';
  socket.on('data', (chunk) => {
    text += chunk;
    if (!text.includes('\r\n\r\n')) {
      return;
    }
    console.log(text.split('\r\n')[0]);
    if (mine === 1) {
      socket.end(
        'HTTP/1.1 103 Early Hints\r\nLink: </style.css>; rel=preload\r\n\r\n' +
        'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTrailer: X-End\r\n\r\n' +
        '5\r\nhello\r\n0\r\nX-End: yes\r\n\r\n',
      );
    } else {
      socket.end('HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nclose body');
    }
  });
});
server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  const first = http.get({ host: '127.0.0.1', port, path: '/one', agent: false }, (res) => {
    const chunks = [];
    res.on('data', (chunk) => chunks.push(chunk));
    res.on('end', () => {
      console.log(res.statusCode, Buffer.concat(chunks).toString(), res.trailers['x-end']);
      http.get({ host: '127.0.0.1', port, path: '/two', agent: false }, (res2) => {
        const chunks2 = [];
        res2.on('data', (chunk) => chunks2.push(chunk));
        res2.on('end', () => {
          console.log(res2.statusCode, Buffer.concat(chunks2).toString());
          server.close(() => console.log('closed'));
        });
      });
    });
  });
  first.on('information', (info) => {
    console.log('information', info.statusCode, info.headers.link);
  });
});
