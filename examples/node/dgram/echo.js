// node:dgram echo: a server socket bound to an ephemeral loopback port sends each
// datagram back in upper case, and a client sends one and reads the reply.
import dgram from 'node:dgram';

const server = dgram.createSocket('udp4');
server.on('error', (err) => {
  console.log('server error', err.message);
  server.close();
});
server.on('message', (msg, rinfo) => {
  console.log('server got', msg.toString(), rinfo.family, rinfo.address, typeof rinfo.port, rinfo.size);
  server.send(msg.toString().toUpperCase(), rinfo.port, rinfo.address, (err, bytes) => {
    console.log('server sent', err, bytes);
  });
});
server.on('listening', () => {
  const address = server.address();
  console.log('listening', address.address, address.family, typeof address.port);
  const client = dgram.createSocket('udp4');
  client.on('message', (msg, rinfo) => {
    console.log('client got', msg.toString(), rinfo.port === address.port);
    client.close(() => console.log('client closed'));
    server.close(() => console.log('server closed'));
  });
  client.send(Buffer.from('hello'), address.port, '127.0.0.1', (err, bytes) => {
    console.log('client sent', err, bytes);
  });
});
server.bind(0, '127.0.0.1');
