// node:dgram socket life: an AbortSignal closing a socket, Symbol.asyncDispose, a close
// queued behind sends, reuseAddr, a bind to a port in use, a bind lookup error and
// unref.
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

// An aborted signal closes the socket.
const controller = new AbortController();
const aborted = dgram.createSocket({ type: 'udp4', signal: controller.signal });
aborted.on('close', () => log('aborted socket closed'));
const abortedClosed = once(aborted, 'close');
controller.abort();
await abortedClosed;
const preAborted = dgram.createSocket({ type: 'udp4', signal: AbortSignal.abort() });
preAborted.on('close', () => log('pre-aborted closed'));
await once(preAborted, 'close');

// Symbol.asyncDispose closes the socket and resolves to undefined.
const disposable = dgram.createSocket('udp4');
disposable.bind(0, '127.0.0.1');
await once(disposable, 'listening');
log('dispose result', await disposable[Symbol.asyncDispose]());
log('dispose again', await disposable[Symbol.asyncDispose]());

// Closing with a send queued behind the bind closes the socket, and node drops the send.
// The example waits for the close, not for a fixed time, so a busy machine cannot change
// the output.
const queued = dgram.createSocket('udp4');
queued.send('late', port, '127.0.0.1', (err, bytes) => log('queued send', err, bytes));
const queuedClosed = new Promise((resolve) => queued.close(() => { log('queued closed'); resolve(); }));
await queuedClosed;

// reuseAddr lets two sockets bind one port.
const first = dgram.createSocket({ type: 'udp4', reuseAddr: true });
first.bind(0, '127.0.0.1');
await once(first, 'listening');
const second = dgram.createSocket({ type: 'udp4', reuseAddr: true });
second.bind(first.address().port, '127.0.0.1', () => log('reuseAddr bind', second.address().port === first.address().port));
await once(second, 'listening');
first.close(); second.close();

// Binding a port in use reports EADDRINUSE as an error event.
const holder = dgram.createSocket('udp4');
holder.bind(0, '127.0.0.1');
await once(holder, 'listening');
const clash = dgram.createSocket('udp4');
clash.on('error', (err) => { log('clash', err.code, err.syscall, err.address, err.port === holder.address().port); clash.close(); });
const clashClosed = new Promise((resolve) => clash.on('close', resolve));
clash.bind(holder.address().port, '127.0.0.1');
await clashClosed;
holder.close();

// A bind lookup error is emitted as error.
const badBind = dgram.createSocket('udp4');
badBind.on('error', (err) => { log('bad bind', err.code, err.syscall); badBind.close(); });
const badBindClosed = new Promise((resolve) => badBind.on('close', resolve));
badBind.bind(0, '::1');
await badBindClosed;

// An unreferenced socket does not keep the loop alive.
const idle = dgram.createSocket('udp4');
idle.bind(0, '127.0.0.1');
idle.unref();
server.unref();
log('done');
