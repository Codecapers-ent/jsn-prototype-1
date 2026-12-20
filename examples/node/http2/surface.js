// node:http2's exports and its session-less functions: packing and unpacking SETTINGS,
// the default settings, constants and argument errors.
import http2 from 'node:http2';
import * as named from 'node:http2';

// createSecureServer needs node:tls, which jsn does not have yet, so it is left out here.
console.log(Object.keys(http2).filter((name) => name !== 'createSecureServer').sort().join(','));
console.log(typeof named.connect, typeof named.createServer, typeof named.sensitiveHeaders);
console.log(JSON.stringify(http2.getDefaultSettings()));
const packed = http2.getPackedSettings({ headerTableSize: 100, enablePush: false, maxFrameSize: 20000, customSettings: { 9: 1 } });
console.log(packed.toString('hex'));
console.log(JSON.stringify(http2.getUnpackedSettings(packed)));
for (const bad of [
  () => http2.getPackedSettings({ maxFrameSize: 1 }),
  () => http2.getPackedSettings({ enablePush: 'yes' }),
  () => http2.getUnpackedSettings(Buffer.alloc(5)),
  () => http2.getUnpackedSettings('x'),
  () => http2.createServer({ settings: 1 }),
  () => http2.connect('ftp://example.com'),
]) {
  try {
    bad();
    console.log('no error');
  } catch (err) {
    console.log(err.name, err.code, err.message);
  }
}
const c = http2.constants;
console.log(c.NGHTTP2_SESSION_SERVER, c.HTTP2_HEADER_STATUS, c.HTTP_STATUS_OK, c.NGHTTP2_REFUSED_STREAM, Object.keys(c).length);
console.log(typeof http2.Http2ServerRequest, typeof http2.Http2ServerResponse.prototype.writeHead);
