// node:dgram lookups and BlockLists: a custom lookup function and its errors,
// localhost through dns.lookup, and the send and receive BlockLists.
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

// A connect lookup error goes to the callback; a send lookup error to the send callback.
const lookupFails = dgram.createSocket({ type: 'udp4', lookup: (host, family, cb) => {
  if (host === 'somewhere') cb(Object.assign(new Error('nope ' + host + ' ' + family), { code: 'EFAKE' }));
  else process.nextTick(cb, null, host, family);
} });
lookupFails.connect(1234, 'somewhere', (err) => log('connect lookup error', err.message, err.code));
lookupFails.send('x', 1234, 'somewhere', (err) => log('send lookup error', err.message));
await new Promise((resolve) => setTimeout(resolve, 50));
lookupFails.close();

const customLookup = dgram.createSocket({ type: 'udp4', lookup: (host, family, cb) => { log('custom lookup', host, family); cb(null, '127.0.0.1', 4); } });
customLookup.send('via lookup', port, 'echo-host', (err, bytes) => log('custom send', err, bytes));
await once(customLookup, 'message');
customLookup.close();

// localhost goes through dns.lookup.
const viaDns = dgram.createSocket('udp4');
viaDns.send('dns', port, 'localhost', (err) => log('localhost send', err));
const [dnsReply, dnsInfo] = await once(viaDns, 'message');
log('localhost reply', dnsReply.toString(), dnsInfo.address);
viaDns.close();

// A send BlockList refuses the address; a receive BlockList drops the datagram.
const sendBlock = new BlockList();
sendBlock.addAddress('127.0.0.1');
const blockedSender = dgram.createSocket({ type: 'udp4', sendBlockList: sendBlock });
blockedSender.send('blocked', port, '127.0.0.1', (err) => log('blocked send', err.code, err.message));
await new Promise((resolve) => setTimeout(resolve, 50));
try { blockedSender.connectSync(port, '127.0.0.1'); } catch (e) { log('blocked connectSync', e.code); }
blockedSender.connect(port, '127.0.0.1', (err) => log('blocked connect', err && err.code));
await new Promise((resolve) => setTimeout(resolve, 50));
blockedSender.close();

const receiveBlock = new BlockList();
receiveBlock.addAddress('127.0.0.1');
const deaf = dgram.createSocket({ type: 'udp4', receiveBlockList: receiveBlock });
deaf.on('message', () => log('deaf got a message'));
deaf.bind(0, '127.0.0.1');
await once(deaf, 'listening');
const shout = dgram.createSocket('udp4');
shout.send('ignored', deaf.address().port, '127.0.0.1');
await new Promise((resolve) => setTimeout(resolve, 100));
shout.close();
deaf.close();

server.close();
