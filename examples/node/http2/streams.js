// node:http2 streams: response trailers asked for with waitForTrailers, an
// informational 103 header block, a server push, and a stream the client resets.
import http2 from 'node:http2';

// The client resets its /reset stream once the server has the stream, not after a fixed
// time, so a busy machine cannot change the output.
let resetReachedServer;
const server = http2.createServer();
server.on('stream', (stream, headers) => {
  if (headers[':path'] === '/reset') {
    stream.on('close', () => console.log('server reset stream closed', stream.rstCode));
    resetReachedServer();
    return;
  }
  stream.additionalHeaders({ ':status': 103, link: '</style.css>; rel=preload' });
  stream.pushStream({ ':path': '/style.css' }, (err, push) => {
    console.log('push', err, typeof push.id);
    push.respond({ ':status': 200, 'content-type': 'text/css' });
    push.end('body{}');
  });
  stream.respond({ ':status': 200 }, { waitForTrailers: true });
  stream.on('wantTrailers', () => stream.sendTrailers({ 'x-checksum': 'abc' }));
  stream.end('main body');
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`);
  client.on('stream', (push, headers) => {
    console.log('client got push', headers[':path']);
    push.on('push', (h) => console.log('push response', h[':status'], h['content-type']));
    push.setEncoding('utf8');
    push.on('data', (d) => console.log('push data', d));
  });
  const req = client.request({ ':path': '/' });
  req.on('headers', (h) => console.log('info headers', h[':status'], h.link));
  req.on('response', (h) => console.log('response', h[':status']));
  req.on('trailers', (t) => console.log('trailers', t['x-checksum']));
  req.setEncoding('utf8');
  req.on('data', (d) => console.log('data', d));
  req.on('end', () => {
    const reset = client.request({ ':path': '/reset' });
    reset.on('close', () => {
      console.log('client reset closed', reset.rstCode);
      client.close();
      server.close();
    });
    reset.on('error', (err) => console.log('reset error', err.code));
    resetReachedServer = () => reset.close(http2.constants.NGHTTP2_CANCEL);
  });
  req.end();
});
