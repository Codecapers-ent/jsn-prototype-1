// node:http2 session features: SETTINGS exchange, PING with a payload, local and remote
// settings, the session state, and a GOAWAY that ends the client.
//
// The server and the client run in one process, and how their events interleave depends on
// when the system delivers the loopback data, which changes from run to run on macOS, for
// node too. So each end keeps its own log, in its own order, and both are printed at the end.
import http2 from 'node:http2';

const serverLog = [];
const clientLog = [];
const server = http2.createServer({ settings: { maxConcurrentStreams: 50 } });
server.on('session', (session) => {
  session.on('localSettings', (settings) => serverLog.push(['server localSettings', settings.maxConcurrentStreams]));
  session.on('remoteSettings', (settings) => {
    serverLog.push(['server remoteSettings', settings.initialWindowSize, settings.enablePush]);
    session.ping(Buffer.from('abcdefgh'), (err, duration, payload) => {
      serverLog.push(['server ping', err, typeof duration, payload.toString()]);
      session.goaway(http2.constants.NGHTTP2_NO_ERROR);
    });
  });
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`, {
    settings: { initialWindowSize: 100000, enablePush: false },
  });
  client.on('remoteSettings', (settings) => {
    clientLog.push(['client remoteSettings', settings.maxConcurrentStreams]);
    clientLog.push(['client localSettings', client.localSettings.initialWindowSize, client.localSettings.enablePush]);
    const state = client.state;
    clientLog.push(['client state', typeof state.effectiveLocalWindowSize, state.nextStreamID, typeof state.outboundQueueSize]);
  });
  client.on('ping', (payload) => clientLog.push(['client ping event', payload.toString()]));
  client.on('goaway', (code, lastStreamID, opaqueData) => {
    clientLog.push(['client goaway', code, lastStreamID, opaqueData?.length ?? 0]);
    client.close(() => {
      clientLog.push(['client closed', client.closed, client.destroyed]);
      server.close(() => {
        for (const line of [...serverLog, ...clientLog, ['server closed']]) {
          console.log(...line);
        }
      });
    });
  });
});
