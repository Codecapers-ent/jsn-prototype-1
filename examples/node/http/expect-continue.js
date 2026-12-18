// Expect: 100-continue: the server answers checkContinue, the client
// hears continue and sends its body.
import http from 'node:http';

const server = http.createServer();
server.on('checkContinue', (req, res) => {
  console.log('checkContinue', req.headers.expect);
  res.writeContinue();
  const chunks = [];
  req.on('data', (chunk) => chunks.push(chunk));
  req.on('end', () => {
    console.log(Buffer.concat(chunks).toString());
    res.end('accepted');
  });
});
server.listen(0, '127.0.0.1', () => {
  const req = http.request({
    host: '127.0.0.1',
    port: server.address().port,
    path: '/upload',
    method: 'POST',
    headers: { expect: '100-continue' },
  }, (res) => {
    const chunks = [];
    res.on('data', (chunk) => chunks.push(chunk));
    res.on('end', () => {
      console.log(res.statusCode, Buffer.concat(chunks).toString());
      server.close(() => console.log('closed'));
    });
  });
  req.on('continue', () => {
    console.log('continue');
    req.end('the body');
  });
  req.flushHeaders();
});
