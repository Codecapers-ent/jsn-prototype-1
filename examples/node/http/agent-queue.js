// An agent with one socket: the second request waits in the queue and
// reuses the socket when the first response ends.
import http from 'node:http';

let count = 0;
const server = http.createServer((req, res) => {
  count += 1;
  res.end('response ' + count);
});
const agent = new http.Agent({ keepAlive: true, maxSockets: 1 });
server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  let done = 0;
  for (const path of ['/one', '/two']) {
    const req = http.get({ host: '127.0.0.1', port, path, agent }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => {
        console.log(Buffer.concat(chunks).toString(), 'reused=' + req.reusedSocket);
        done += 1;
        if (done === 2) {
          agent.destroy();
          server.close(() => console.log('closed'));
        }
      });
    });
  }
});
