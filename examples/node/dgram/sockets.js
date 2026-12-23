// node:dgram sending: sends queued behind an implicit bind, the argument forms of
// send, connect with a callback, sends on a connected socket and disconnect, against an
// echo socket on an ephemeral loopback port.
import dgram from 'node:dgram';
import { BlockList } from 'node:net';
import { once } from 'node:events';

const log = (...a) => console.log(...a);

async function echoServer() {
  const server = dgram.createSocket({ type: 'udp4' }, (msg, rinfo) => {
    log('server message', JSON.stringify(msg.toString()), msg.length, rinfo.size, rinfo.family);
    server.send(msg, rinfo.port, rinfo.address);
  });
  server.bind({ port: 0, address: '127.0.0.1', exclusive: true }, function () {
    log('bind callback this is server', this === server);
  });
  await once(server, 'listening');
  return server;
}

const server = await echoServer();
const port = server.address().port;

// Sends before the socket is bound are queued until the implicit bind finishes.
const client = dgram.createSocket('udp4');
const received = [];
// Resolves once the five echoes are back, however long a slow machine takes.
let allEchoed;
const echoed = new Promise((resolve) => { allEchoed = resolve; });
client.on('message', (msg) => {
  received.push(msg.toString());
  if (received.length === 5) allEchoed();
});
client.send('one', port, '127.0.0.1', (err, bytes) => log('send one', err, bytes));
client.send(['t', Buffer.from('w'), new Uint8Array([111])], port, '127.0.0.1', (err, bytes) => log('send list', err, bytes));
client.send(Buffer.from('xthreex'), 1, 5, port, '127.0.0.1', (err, bytes) => log('send slice', err, bytes));
client.send(new DataView(new Uint8Array([102, 111, 117, 114]).buffer), port, (err, bytes) => log('send default address', err, bytes));
client.send([], port, '127.0.0.1', (err, bytes) => log('send empty', err, bytes));
log('queue count while binding', client.getSendQueueCount());
await echoed;
log('received', received.sort().join(','));

// connect with a callback, send on the connected socket, then disconnect.
const connected = dgram.createSocket('udp4');
connected.connect(port, '127.0.0.1', function () {
  log('connect callback', this === connected, connected.remoteAddress().port === port);
  connected.send('hi', (err, bytes) => log('connected send', err, bytes));
  connected.send(Buffer.from('abcdef'), 2, 2, (err, bytes) => log('connected slice', err, bytes));
});
const [reply] = await once(connected, 'message');
log('connected reply', reply.toString());
await once(connected, 'message');
connected.disconnect();
log('after disconnect remote throws', (() => { try { connected.remoteAddress(); } catch (e) { return e.code; } })());
connected.close();

client.close();
server.close();
