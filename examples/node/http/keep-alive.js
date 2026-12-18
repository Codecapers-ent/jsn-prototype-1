// Two requests over one keep-alive connection through an agent.
import http from 'node:http';

let count = 0;
const server = http.createServer((req, res) => {
  count += 1;
  res.end('response ' + count);
});
const agent = new http.Agent({ keepAlive: true });

server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  const first = http.get({ host: '127.0.0.1', port, path: '/one', agent }, (res) => {
    res.resume();
    res.on('end', () => {
      console.log('first done');
      setImmediate(() => {
      const second = http.get({ host: '127.0.0.1', port, path: '/two', agent }, (res2) => {
        const chunks = [];
        res2.on('data', (chunk) => chunks.push(chunk));
        res2.on('end', () => {
          console.log(Buffer.concat(chunks).toString());
          console.log('reused', second.reusedSocket);
          agent.destroy();
          server.close(() => console.log('closed'));
        });
      });
      });
    });
  });
  first.on('error', (error) => console.log('error', error.code));
});
