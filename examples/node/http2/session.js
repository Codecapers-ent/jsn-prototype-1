// node:http2 session features: SETTINGS exchange, PING with a payload, local and remote
// settings, the session state, and a GOAWAY that ends the client.
import http2 from 'node:http2';

const server = http2.createServer({ settings: { maxConcurrentStreams: 50 } });
server.on('session', (session) => {
  session.on('localSettings', (settings) => console.log('server localSettings', settings.maxConcurrentStreams));
  session.on('remoteSettings', (settings) => {
    console.log('server remoteSettings', settings.initialWindowSize, settings.enablePush);
    session.ping(Buffer.from('abcdefgh'), (err, duration, payload) => {
      console.log('server ping', err, typeof duration, payload.toString());
      session.goaway(http2.constants.NGHTTP2_NO_ERROR);
    });
  });
});
server.listen(0, '127.0.0.1', () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`, {
    settings: { initialWindowSize: 100000, enablePush: false },
  });
  client.on('remoteSettings', (settings) => {
    console.log('client remoteSettings', settings.maxConcurrentStreams);
    console.log('client localSettings', client.localSettings.initialWindowSize, client.localSettings.enablePush);
    const state = client.state;
    console.log('client state', typeof state.effectiveLocalWindowSize, state.nextStreamID, typeof state.outboundQueueSize);
  });
  client.on('ping', (payload) => console.log('client ping event', payload.toString()));
  client.on('goaway', (code, lastStreamID, opaqueData) => {
    console.log('client goaway', code, lastStreamID, opaqueData?.length ?? 0);
    client.close(() => {
      console.log('client closed', client.closed, client.destroyed);
      server.close(() => console.log('server closed'));
    });
  });
});
