# jsn audit

Date: 2026-12-17. The Zig code that replaced the embedded Node.js JavaScript was audited at main 8dedea7 (code and binaries) and 84b11ef (behaviour comparison). This is a review only: no module code was changed. The TypeScript and JavaScript standard library results are rechecked separately and recorded in their own section below.

## Summary

- **Binaries: clean.** No JavaScript source, no compiler code and no eval or JIT path is built into the runtime library files or into a compiled program, and no runtime is built into the compiler.
- **Code quality: smelly.** The modules work, but most are a line-by-line transliteration of node's JavaScript that keeps its state in JavaScript objects with string keys and calls its own functions by name while running. Helpers are copied between files, several large modules have very few unit tests, and the biggest change landed as one 74k-line commit.
- **Faithfulness to node: mixed.** Modules whose JavaScript was in the repo (buffer, path, querystring, events, util, assert, string_decoder, timers/promises) follow that JavaScript closely. fs, crypto, streams, os, URL and Web Streams never had JavaScript in the repo; they were written fresh in Zig from node's API and differ from node in the ways listed below. CLAUDE.md now requires a faithful translation of node's source (commit fd388ed).
- **Broken build (since fixed):** commit 4f191d7 removed five Temporal entries from the `Intrinsic` enum, and main did not build until d8603e5 restored them.

## Commits reviewed

The embedded JavaScript in `src/node/` was replaced with Zig over about 25 commits on 2026-12-17, from ac0a500 ("Banned embedded JavaScript and made seven Node modules native") to 8dedea7 ("Added os, process properties, URL, console, stream, Web Streams, fs and crypto"). The last JavaScript files were deleted in d74015f and 84b11ef. Before ac0a500, `src/lib/node-modules.zig` built 39 JavaScript files into the compiler with `@embedFile`.

## Broken build on 4f191d7

4f191d7 ("Removed the dead import.meta.jsn machinery") deleted `temporal_plain_time_prototype`, `temporal_plain_date_time_prototype`, `temporal_plain_year_month_prototype`, `temporal_plain_month_day_prototype` and `temporal_zoned_date_time_prototype` from the `Intrinsic` enum in `src/runtime/runtime-state.zig`, though the Temporal files added in 8d8ac2e to 4e10b75 still use them. The runtime failed to compile with 10 errors, and the Test Compiler workflow failed on 4f191d7, 9c55c36 and 8dedea7, although the commit message says the build and tests passed. It looks like a merge that dropped another agent's changes. d8603e5 restored the five lines.

## Code quality

- **Transliterated JavaScript, not native Zig.** Most modules keep their state in a JavaScript object keyed by strings and reach their own functions by name at run time: across `src/runtime/builtins/node-*.zig` there are about 1,060 `state_get` calls, 860 `call_method` calls, 290 `read_global` calls and 190 `call_state` calls, plus `node-primordials.zig`, a Zig copy of node's primordials. The worst case is `node-buffer-module.zig` (190 state lookups in 4,061 lines), then `node-events.zig` and `node-util.zig`. `node-path.zig` and `node-querystring.zig` are written as real Zig and are the exceptions. The pattern is slow and hard to follow, though it does keep the code close to node's.
- **Copied helpers.** `call_method` is defined in 8 files, `make_module_state` in 8, `throw_invalid_arg_type` in 7, `join_text` in 7 and `number_value` in 6, although `node-shared.zig` exists for shared helpers.
- **Assertions that check nothing.** 28 asserts end in `or true`, such as `assert(mode <= 0o7777 or true)` in `node-fs.zig` line 3055, in `node-fs.zig`, `node-url-parser.zig` and `node-url-pattern.zig`.
- **Thin unit tests.** Lines of code against lines of tests: `node-web-streams.zig` 5,347 / 16, `node-crypto.zig` 7,195 / 93, `node-fs.zig` 7,762 / 132, `node-url.zig` 3,328 / 221, `node-url-parser.zig` 3,180 / 200. These files cannot reach the repo's 90% coverage goal.
- **One very large commit.** 8dedea7 adds 74,173 lines across 115 files (os, URL, console, stream, Web Streams, fs and crypto) in one change, which is too big to review.
- **Home-made cryptography.** `node-crypto-core.zig` implements AES-192, RIPEMD-160, AES-GCM, AES-CCM and ChaCha20-Poly1305 itself, because `std.crypto` lacks them or has only one-shot forms. Its unit tests are 1,435 lines; home-made cryptography needs checking against published test vectors.
- **Module dispatch by string.** `evaluate_native_module` in `node-modules.zig` picks a module with 52 `std.mem.eql` comparisons on its path.
- **Dead JavaScript left behind.** 23 JavaScript files (12,040 lines) stayed in `src/node/` after their Zig replacements, although CLAUDE.md asks for them to be removed. They were deleted later in d74015f and 84b11ef.

## Binary check

Built locally with Zig 0.16.0 (`zig build`), at 8dedea7 with the five enum lines restored, and inspected:

- **Runtime library files** (`zig-out/lib/jsn-runtime-x86_64` and `-aarch64`): static PIE, stripped. The dynamic symbol table holds 115 symbols, all `jsn_` exports, and no imports. No segment is both writable and executable. The only `mprotect` and `VirtualProtect` calls set no-access guard pages (`protect_none`).
- **No JavaScript inside:** 95 random lines from the removed JavaScript files appear in none of the runtime files, the compiler or a compiled program. The largest strings in the runtime are the Intl and time zone tables.
- **No compiler inside:** of 402 string literals from `src/lib/` and `src/main.zig`, 335 are in the compiler and none of the compiler-only ones are in the runtime or a compiled program; the one shared string is the eval error message. No file in `src/runtime/` imports from `src/lib/`.
- **No runtime inside the compiler:** none of 200 samples of the runtime's machine code appear in `zig-out/bin/jsn`. With `zig-out/lib` moved away, jsn reports the missing library file and stops.
- **Compiled program:** a test program using buffer, path, util, assert, events and querystring compiled to a static executable with no dynamic loader and no writable and executable segment. `eval`, `new Function` and the `AsyncFunction` constructor all throw `EvalError`.

## Faithfulness to node's JavaScript

The removed JavaScript was node v26.15.0's own `lib/` source with jsn's edits (deprecated APIs left out, some features stubbed). Spot checks compared the Zig with both the removed JavaScript in the repo's history and node v26.15.0's `lib/`.

- **Close translations:** where JavaScript existed, the Zig follows it function by function. For example, `from_value` in `node-buffer-module.zig` makes the same checks in the same order as `Buffer.from` in node's `lib/buffer.js` (string, any ArrayBuffer, `valueOf`, `fromObject`, `Symbol.toPrimitive`) and throws the same `ERR_INVALID_ARG_TYPE`.
- **Fresh implementations:** fs, crypto, stream, os, URL and Web Streams had no JavaScript in the repo. Their files say they "follow" node, but they are new designs: for example `node-stream.zig` keeps each stream's state in its own record in a WeakMap rather than translating `lib/internal/streams/`, and `node-crypto.zig` is written from node's API rather than `lib/internal/crypto/`.

### Behaviour differences found

Five test programs (about 150 checks over buffer, fs, crypto, streams, path, util, events, assert, querystring and string_decoder) were compiled with jsn and compared with node. fs matched completely, including the order of callbacks, timers, immediates, ticks and promises. These differences change behaviour:

| Area | Difference | Where |
|---|---|---|
| crypto | `createHash('shake128' / 'shake256', { functionName, customization })` ignores both cSHAKE options without an error and returns the plain SHAKE digest. Node v26 supports them (`normalizeCShakeParameter` in `lib/internal/crypto/hash.js`). A program gets the wrong hash silently. | `read_output_length` and `make_hash`, `src/runtime/builtins/node-crypto.zig` lines 992 and 1233 |
| crypto | `pbkdf2Sync` / `pbkdf2` with no digest names the argument `"algorithm"` in its `ERR_INVALID_ARG_TYPE` message; node names it `"digest"`. | `read_pbkdf2_task`, `node-crypto.zig` line 2702 |
| crypto | `generateKeyPairSync` and the other asymmetric key functions (RSA, EC, Ed25519, Diffie-Hellman, X.509, sign and verify) throw `ERR_NOT_IMPLEMENTED`. | `node-crypto.zig`, recorded in `docs/crypto.md` |
| streams | With both a `'readable'` and a `'data'` listener, node lets `'readable'` take over and sends no `'data'` (nor `'end'` until something reads). jsn still sends `'data'`, `'end'` and `'close'`. | flowing and readable handling, `src/runtime/builtins/node-stream.zig` around lines 1365 and 1848 |
| streams | Some events fire in a different order: the `'error'` for a write after `end()` comes after other queued work, and a `pipeline` with an async generator finishes before a parallel `pipeline` where node finishes it after. | `node-stream.zig` |
| buffer | The largest Buffer is 4 GiB (`byte_length_max = 1 << 32`), so `Buffer.alloc` says `<= 4294967296` where node says `<= 9007199254740991`. This is a runtime limit on typed arrays rather than part of the translation. | `src/runtime/typed-array-buffer.zig` line 26, read by `node-buffer-binding.zig` line 162 |
| fs | The `'as'`, `'sa'`, `'as+'` and `'sa+'` open flags use `O_DSYNC`; node uses `O_SYNC`. (`'wx'` and `'wx+'` leave out `O_TRUNC`, which makes no difference with `O_EXCL`.) | `flags_of_text`, `src/runtime/builtins/node-fs.zig` line 1171 |
| fs | Callback and promise forms run the same synchronous operation on the immediate queue instead of a thread pool, and read `setImmediate` from the global object when called, so a program that replaces `globalThis.setImmediate` changes how fs callbacks run. | `queue_task`, `node-fs.zig` line 4972 |
| util | `util.format('%o', [1])` leaves out hidden properties (`[ 1 ]` instead of `[ 1, [length]: 1 ]`), and `util.inspect` prints symbol keys as `Symbol(k): 1` instead of `[Symbol(k)]: 1`. `util.inspect` is jsn's own `src/runtime/inspect.zig`, not a translation of node's `lib/internal/util/inspect.js`. | `src/runtime/inspect.zig` around line 574, `node-util.zig` |
| events | No `MaxListenersExceededWarning` is emitted when an emitter passes its listener limit; the list is only marked as warned. This was already left out of the repo's JavaScript (`src/node/events.js`) and the Zig copies it. | `node-events.zig` line 1339 |

### Every test and its result

Each program prints one line per check; jsn's output was compared with node's line by line. A check that matched gave the same value, or the same error class, code and message.

| Program | Checks | Matched node | Differed |
|---|---|---|---|
| buffer.mjs | 40 | 39 | `alloc-neg` (4 GiB limit in the message). `poolSize` differs from node v22 but matches node v26. |
| fs.mjs | 32 | 32 | none, including the order of callbacks, timers, immediates, ticks, microtasks and promises |
| crypto.mjs | 40 | 38 | `pbkdf2-nodigest` (argument name), `keypair` (not implemented). The cSHAKE options were checked in a separate program, cs.mjs. |
| stream.mjs | 14 | 11 | `r2-events` ('readable' plus 'data'), `w2-error` and `pipeline` (event order) |
| misc.mjs | 23 | 21 | `format` (`%o`), `inspect` (symbol keys), and the missing `MaxListenersExceededWarning` |
| cs.mjs | 1 | 0 | cSHAKE `customization` ignored: the digest equals plain SHAKE128's |

The checks, by name:

- **buffer.mjs:** from-str, from-b64, from-b64url, from-arr, from-ab-off, from-ab-oob, from-num, from-null, from-valueof, from-toprim, alloc-fill, alloc-neg, alloc-bad-enc, bytelen, compare, concat, concat-bad, indexOf, read, read-oob, read-bad-off, write, write-range, write-str, fill, fill-hex-bad, swap, swap-bad, tojson, equals, subarray, latin1, ucs2, isenc, tostr-range, inspect (console.log of a Buffer), copy, copyBytesFrom, poolSize, utf8-invalid.
- **fs.mjs:** write, read, read-buf, read-missing, read-dir, append, wx-exists, bad-flag, null-byte, bad-path-type, mkdir-rec, mkdir-rec-again, mkdir-exists, readdir, readdir-types, readdir-rec, stat, stat-missing-nothrow, exists, rename, copy-excl, rmdir-nonempty, rm-noforce, rm-force, unlink-dir, fd (open, read, write and close), close-bad, access, constants, realpath, opts-bad-enc, order (callback, promise and timer order).
- **crypto.mjs:** sha256, sha256-upper, md5-latin1, sha512-256, sha3, shake, ripemd, bad-alg, alg-type, update-type, double-digest, hash-copy, hash-once, hmac, hmac-twice, getHashes, pbkdf2, pbkdf2-bad, pbkdf2-nodigest, hkdf, scrypt, scrypt-badN, aes-cbc, aes-192-ctr, aes-gcm, aes-gcm-badtag, aes-badkey, aes-badpad, chacha, tse (timingSafeEqual), randomBytes, randomInt, randomInt-bad, uuid, getCiphers, sign, keypair, secretkey, webcrypto, subtle (SHA-256 digest).
- **stream.mjs:** highWaterMark defaults, 'readable' plus 'data' listeners with setEncoding, write return values and writableNeedDrain, write order with end, Transform with flush in pipeline, pipeline error, stream/promises pipeline with an async generator, filter and map with toArray, write after end (callback and 'error' event), destroy with an error, finished, pushing a number to a byte-mode stream.
- **misc.mjs:** path (join, resolve, relative, parse, win32.join, normalize, extname, basename, format), path-bad, matchesGlob, util.format, util.inspect, isDeepStrictEqual, util.types, promisify, parseArgs, parseArgs-bad, styleText, EventEmitter order (on, prependListener, once), emit-error, emit-error-nonerr, maxlisteners, assert.deepStrictEqual, strictEqual, throws, ok, querystring parse and stringify, StringDecoder, events.once.

The code reading compared these functions line by line: `Buffer.from` (`from_value` in `node-buffer-module.zig`) against node's `lib/buffer.js`; the fs open flags (`flags_of_text` in `node-fs.zig`) against `stringToFlags` in `lib/internal/fs/utils.js`; `read_path` against node's path validation; and the Hash constructor, `update` and `digest` (`node-crypto.zig` from line 1291) against `lib/internal/crypto/hash.js`.

### Test caveat

The Zig was compared with node v26.15.0's source, but the behaviour tests ran against node v22.23.5, because installing node v26 was blocked in the review environment. Differences that come from node changing between v22 and v26 were set aside after checking v26's source: for example `Buffer.poolSize` is 65536 in v26 (jsn matches v26) and 8192 in v22. A run against node v26 may find a few more differences.

## TypeScript and JS standard library results

The recheck of the TypeScript and JavaScript standard library results is in progress; this section will be filled in when it finishes.

## Suggested next steps

These are for the agent that owns Node.js compatibility, under CLAUDE.md's new faithful translation rule:

1. Support cSHAKE `functionName` and `customization`, or throw for them, so no wrong digest is returned silently.
2. Translate the `'readable'` and `'data'` listener rules and the event order from `lib/internal/streams/readable.js` and `writable.js`.
3. Name the `digest` argument in the pbkdf2 error, and use `O_SYNC` for the `'as'` family of flags.
4. Emit `MaxListenersExceededWarning` as node does.
5. Put the copied helpers in `node-shared.zig`, remove the `or true` asserts, and add unit tests to Web Streams, crypto, fs and URL to reach 90% coverage.

## Appendix: the test programs

Each program was compiled with `jsn <program> <executable>`, run, and its output compared with `node <program>`.

### buffer.mjs

```js
import { Buffer } from 'node:buffer';
const t = (n, f) => { try { console.log(n, JSON.stringify(f())); } catch (e) { console.log(n, 'THROW', e.name, e.code, e.message); } };
t('from-str', () => Buffer.from('héllo').toString('hex'));
t('from-b64', () => Buffer.from('aGVsbG8=', 'base64').toString());
t('from-b64url', () => Buffer.from('_-8', 'base64url').toString('hex'));
t('from-arr', () => [...Buffer.from([256, -1, 3.7, '5'])]);
t('from-ab-off', () => [...Buffer.from(new Uint8Array([1,2,3,4]).buffer, 1, 2)]);
t('from-ab-oob', () => Buffer.from(new ArrayBuffer(4), 5));
t('from-num', () => Buffer.from(5));
t('from-null', () => Buffer.from(null));
t('from-valueof', () => Buffer.from(new String('abc')).toString());
t('from-toprim', () => Buffer.from({ [Symbol.toPrimitive]() { return 'xy'; } }).toString());
t('alloc-fill', () => Buffer.alloc(5, 'ab').toString());
t('alloc-neg', () => Buffer.alloc(-1));
t('alloc-bad-enc', () => Buffer.alloc(3, 'a', 'nope'));
t('bytelen', () => [Buffer.byteLength('€'), Buffer.byteLength('aGk=', 'base64'), Buffer.byteLength('abc', 'hex'), Buffer.byteLength('😀', 'utf16le')]);
t('compare', () => [Buffer.compare(Buffer.from('a'), Buffer.from('b')), Buffer.from('abc').compare(Buffer.from('abd'), 0, 2, 0, 2)]);
t('concat', () => Buffer.concat([Buffer.from('ab'), new Uint8Array([99])], 5).toString('hex'));
t('concat-bad', () => Buffer.concat([1]));
t('indexOf', () => [Buffer.from('abcabc').indexOf('c', 3), Buffer.from('abcabc').lastIndexOf(98), Buffer.from('abc').includes('bc'), Buffer.from('abc').indexOf('')]);
t('read', () => { const b = Buffer.from([1,2,3,4,5,6,7,8]); return [b.readUInt32LE(0), b.readInt16BE(2), b.readDoubleLE(0), String(b.readBigUInt64BE(0)), b.readUIntBE(1, 3)]; });
t('read-oob', () => Buffer.alloc(2).readUInt32LE(0));
t('read-bad-off', () => Buffer.alloc(8).readUInt8(1.5));
t('write', () => { const b = Buffer.alloc(8); b.writeUInt16BE(0xbeef, 1); b.writeInt8(-2, 4); return b.toString('hex'); });
t('write-range', () => Buffer.alloc(2).writeUInt8(300, 0));
t('write-str', () => { const b = Buffer.alloc(4); const n = b.write('€€', 1); return [n, b.toString('hex')]; });
t('fill', () => Buffer.alloc(6).fill('ab', 1, 5).toString('hex'));
t('fill-hex-bad', () => Buffer.alloc(4).fill('zz', 'hex'));
t('swap', () => Buffer.from([1,2,3,4]).swap16().toString('hex'));
t('swap-bad', () => Buffer.from([1,2,3]).swap16());
t('tojson', () => Buffer.from('hi').toJSON());
t('equals', () => Buffer.from('a').equals(Buffer.from('a')));
t('subarray', () => Buffer.from('hello').subarray(-3, -1).toString());
t('latin1', () => Buffer.from('ÿé', 'latin1').toString('latin1'));
t('ucs2', () => Buffer.from('hi', 'ucs2').toString('hex'));
t('isenc', () => [Buffer.isEncoding('UTF-8'), Buffer.isEncoding('binary'), Buffer.isEncoding('x')]);
t('tostr-range', () => Buffer.from('hello').toString('utf8', 1, 100));
t('inspect', () => require === undefined);
console.log('inspect', Buffer.from('hi'));
t('copy', () => { const a = Buffer.from('abcd'); const b = Buffer.alloc(3); return [a.copy(b, 1, 2), b.toString('hex')]; });
t('copyBytesFrom', () => [...Buffer.copyBytesFrom(new Uint16Array([1, 0x0203]), 1)]);
t('poolSize', () => Buffer.poolSize);
t('utf8-invalid', () => Buffer.from([0xff, 0x61, 0xc3]).toString());
```

### fs.mjs

```js
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
const t = (n, f) => { try { console.log(n, JSON.stringify(f())); } catch (e) { console.log(n, 'THROW', e.name, e.code, e.syscall, e.errno, String(e.message).replace(/\/tmp\/[^ ']*/g, 'P')); } };
const d = fs.mkdtempSync(path.join(os.tmpdir(), 'dt-'));
const p = (x) => path.join(d, x);
t('write', () => fs.writeFileSync(p('a.txt'), 'hello'));
t('read', () => fs.readFileSync(p('a.txt'), 'utf8'));
t('read-buf', () => fs.readFileSync(p('a.txt')).length);
t('read-missing', () => fs.readFileSync(p('none')));
t('read-dir', () => fs.readFileSync(d));
t('append', () => { fs.appendFileSync(p('a.txt'), '!'); return fs.readFileSync(p('a.txt'), { encoding: 'utf8' }); });
t('wx-exists', () => fs.writeFileSync(p('a.txt'), 'x', { flag: 'wx' }));
t('bad-flag', () => fs.openSync(p('a.txt'), 'q'));
t('null-byte', () => fs.readFileSync('a\0b'));
t('bad-path-type', () => fs.readFileSync(123.5));
t('mkdir-rec', () => fs.mkdirSync(p('x/y/z'), { recursive: true }).replace(d, 'D'));
t('mkdir-rec-again', () => fs.mkdirSync(p('x/y/z'), { recursive: true }));
t('mkdir-exists', () => fs.mkdirSync(p('x')));
t('readdir', () => fs.readdirSync(d).sort());
t('readdir-types', () => fs.readdirSync(d, { withFileTypes: true }).map(e => [e.name, e.isFile(), e.isDirectory()]).sort());
t('readdir-rec', () => fs.readdirSync(d, { recursive: true }).sort());
t('stat', () => { const s = fs.statSync(p('a.txt')); return [s.size, s.isFile(), typeof s.mtimeMs, s.mtime instanceof Date]; });
t('stat-missing-nothrow', () => fs.statSync(p('none'), { throwIfNoEntry: false }));
t('exists', () => [fs.existsSync(p('a.txt')), fs.existsSync(p('none')), fs.existsSync()]);
t('rename', () => { fs.renameSync(p('a.txt'), p('b.txt')); return fs.existsSync(p('b.txt')); });
t('copy-excl', () => fs.copyFileSync(p('b.txt'), p('b.txt'), fs.constants.COPYFILE_EXCL));
t('rmdir-nonempty', () => fs.rmdirSync(p('x')));
t('rm-noforce', () => fs.rmSync(p('nope')));
t('rm-force', () => fs.rmSync(p('nope'), { force: true }));
t('unlink-dir', () => fs.unlinkSync(p('x')));
t('fd', () => { const fd = fs.openSync(p('b.txt'), 'r+'); const b = Buffer.alloc(3); const n = fs.readSync(fd, b, 0, 3, 1); fs.writeSync(fd, 'Z', 0); fs.closeSync(fd); return [n, b.toString(), fs.readFileSync(p('b.txt'), 'latin1')]; });
t('close-bad', () => fs.closeSync(9999));
t('access', () => fs.accessSync(p('none')));
t('constants', () => [fs.constants.O_RDONLY, fs.constants.F_OK, fs.constants.R_OK, fs.constants.COPYFILE_EXCL]);
t('realpath', () => fs.realpathSync(d) === fs.realpathSync(d + '/x/..'));
t('opts-bad-enc', () => fs.readFileSync(p('b.txt'), 'bogus'));
const order = [];
fs.readFile(p('b.txt'), 'utf8', (e, v) => { order.push('readFile:' + v); });
setTimeout(() => order.push('timeout0'), 0);
setImmediate(() => order.push('immediate'));
process.nextTick(() => order.push('tick'));
Promise.resolve().then(() => order.push('micro'));
fs.stat(p('none'), (e) => order.push('statcb:' + e.code));
fsp.readFile(p('b.txt'), 'utf8').then(v => order.push('promise:' + v));
setTimeout(() => { console.log('order', JSON.stringify(order)); fs.rmSync(d, { recursive: true }); }, 50);
```

### crypto.mjs

```js
import crypto from 'node:crypto';
const t = (n, f) => { try { console.log(n, JSON.stringify(f())); } catch (e) { console.log(n, 'THROW', e.name, e.code, e.message); } };
t('sha256', () => crypto.createHash('sha256').update('abc').digest('hex'));
t('sha256-upper', () => crypto.createHash('SHA256').update('abc').digest('base64'));
t('md5-latin1', () => crypto.createHash('md5').update('é', 'latin1').digest('hex'));
t('sha512-256', () => crypto.createHash('sha512-256').update('').digest('hex'));
t('sha3', () => crypto.createHash('sha3-256').update('').digest('hex'));
t('shake', () => crypto.createHash('shake256', { outputLength: 8 }).update('').digest('hex'));
t('ripemd', () => crypto.createHash('ripemd160').update('abc').digest('hex'));
t('bad-alg', () => crypto.createHash('nope'));
t('alg-type', () => crypto.createHash(5));
t('update-type', () => crypto.createHash('sha1').update(5));
t('double-digest', () => { const h = crypto.createHash('sha1'); h.digest(); return h.digest(); });
t('hash-copy', () => { const h = crypto.createHash('sha1').update('a'); const c = h.copy(); h.update('b'); return [h.digest('hex'), c.digest('hex')]; });
t('hash-once', () => crypto.hash('sha1', 'abc'));
t('hmac', () => crypto.createHmac('sha256', 'key').update('msg').digest('hex'));
t('hmac-twice', () => { const h = crypto.createHmac('sha1', 'k'); h.digest(); return h.digest('hex'); });
t('getHashes', () => crypto.getHashes().length > 10);
t('pbkdf2', () => crypto.pbkdf2Sync('pw', 'salt', 1000, 16, 'sha256').toString('hex'));
t('pbkdf2-bad', () => crypto.pbkdf2Sync('pw', 'salt', -1, 16, 'sha256'));
t('pbkdf2-nodigest', () => crypto.pbkdf2Sync('pw', 'salt', 1, 16));
t('hkdf', () => Buffer.from(crypto.hkdfSync('sha256', 'key', 'salt', 'info', 16)).toString('hex'));
t('scrypt', () => crypto.scryptSync('pw', 'salt', 16, { N: 1024 }).toString('hex'));
t('scrypt-badN', () => crypto.scryptSync('pw', 'salt', 16, { N: 1000 }));
t('aes-cbc', () => { const k = Buffer.alloc(16, 1), iv = Buffer.alloc(16, 2); const c = crypto.createCipheriv('aes-128-cbc', k, iv); const e = Buffer.concat([c.update('secret message'), c.final()]); const d = crypto.createDecipheriv('aes-128-cbc', k, iv); return [e.toString('hex'), Buffer.concat([d.update(e), d.final()]).toString()]; });
t('aes-192-ctr', () => { const c = crypto.createCipheriv('aes-192-ctr', Buffer.alloc(24, 3), Buffer.alloc(16, 4)); return Buffer.concat([c.update('hello world'), c.final()]).toString('hex'); });
t('aes-gcm', () => { const c = crypto.createCipheriv('aes-256-gcm', Buffer.alloc(32, 5), Buffer.alloc(12, 6)); c.setAAD(Buffer.from('aad')); const e = Buffer.concat([c.update('data'), c.final()]); return [e.toString('hex'), c.getAuthTag().toString('hex')]; });
t('aes-gcm-badtag', () => { const d = crypto.createDecipheriv('aes-256-gcm', Buffer.alloc(32, 5), Buffer.alloc(12, 6)); d.setAuthTag(Buffer.alloc(16)); d.update(Buffer.from('00', 'hex')); return d.final(); });
t('aes-badkey', () => crypto.createCipheriv('aes-128-cbc', Buffer.alloc(5), Buffer.alloc(16)));
t('aes-badpad', () => { const d = crypto.createDecipheriv('aes-128-cbc', Buffer.alloc(16), Buffer.alloc(16)); d.update(Buffer.alloc(16)); return d.final(); });
t('chacha', () => { const c = crypto.createCipheriv('chacha20-poly1305', Buffer.alloc(32, 7), Buffer.alloc(12, 8), { authTagLength: 16 }); const e = Buffer.concat([c.update('x'), c.final()]); return [e.toString('hex'), c.getAuthTag().toString('hex')]; });
t('tse', () => [crypto.timingSafeEqual(Buffer.from('ab'), Buffer.from('ab')), (() => { try { crypto.timingSafeEqual(Buffer.from('a'), Buffer.from('ab')); } catch (e) { return e.code; } })()]);
t('randomBytes', () => crypto.randomBytes(7).length);
t('randomInt', () => { const v = crypto.randomInt(3, 5); return v >= 3 && v < 5; });
t('randomInt-bad', () => crypto.randomInt(5, 3));
t('uuid', () => /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(crypto.randomUUID()));
t('getCiphers', () => crypto.getCiphers().includes('aes-128-cbc'));
t('sign', () => typeof crypto.createSign);
t('keypair', () => crypto.generateKeyPairSync('ed25519').publicKey.type);
t('secretkey', () => { const k = crypto.createSecretKey(Buffer.alloc(16)); return [k.type, k.symmetricKeySize]; });
t('webcrypto', () => typeof globalThis.crypto.subtle.digest);
globalThis.crypto.subtle.digest('SHA-256', new TextEncoder().encode('abc')).then(d => console.log('subtle', Buffer.from(d).toString('hex')));
```

### stream.mjs

```js
import { Readable, Writable, Transform, PassThrough, pipeline, finished } from 'node:stream';
import { pipeline as pp } from 'node:stream/promises';
const log = (...a) => console.log(...a.map(x => typeof x === 'string' ? x : JSON.stringify(x)));
const r = new Readable({ read() {} });
log('hwm', r.readableHighWaterMark, new Readable({ objectMode: true, read() {} }).readableHighWaterMark, new Writable({ write() {} }).writableHighWaterMark);
const events = [];
const r2 = new Readable({ read() {} });
for (const e of ['data', 'end', 'close', 'pause', 'resume', 'readable']) r2.on(e, (x) => events.push(e + (x !== undefined ? ':' + x : '')));
r2.setEncoding('utf8'); r2.push('a'); r2.push('b'); r2.push(null);
setTimeout(() => log('r2-events', events), 20);
const out = [];
const w = new Writable({ highWaterMark: 3, write(c, enc, cb) { out.push(c.toString()); setImmediate(cb); } });
log('write-ret', w.write('ab'), w.write('cd'), w.writableLength, w.writableNeedDrain);
w.on('drain', () => out.push('DRAIN'));
w.end('ef', () => log('w-out', out));
w.on('finish', () => out.push('FINISH'));
const up = new Transform({ transform(c, e, cb) { cb(null, c.toString().toUpperCase()); }, flush(cb) { this.push('!'); cb(); } });
const got = [];
pipeline(Readable.from(['x', 'y']), up, new Writable({ write(c, e, cb) { got.push(c.toString()); cb(); } }), (err) => log('pipeline', err ? err.code : null, got));
const bad = new Transform({ transform(c, e, cb) { cb(new Error('boom')); } });
pipeline(Readable.from(['z']), bad, new PassThrough(), (err) => log('pipeline-err', err && err.message));
pp(Readable.from([1, 2]), async function* (src) { for await (const x of src) yield String(x * 2); }, new Writable({ write(c, e, cb) { got.push('pp' + c); cb(); } })).then(() => log('pp-done'));
(async () => { const arr = await Readable.from([1, 2, 3, 4]).filter(x => x % 2).map(x => x * 10).toArray(); log('ops', arr); })();
const w2 = new Writable({ write(c, e, cb) { cb(); } });
w2.end(); w2.write('late', (err) => log('write-after-end-cb', err && err.code));
w2.on('error', (e) => log('w2-error', e.code));
const d = new Readable({ read() {} }); d.destroy(new Error('x')); d.on('error', e => log('destroy-err', e.message)); d.on('close', () => log('destroy-close', d.destroyed, d.errored && d.errored.message));
finished(Readable.from([]).resume(), (err) => log('finished', err));
const rr = new Readable({ read() {} }); rr.on('error', e => log('push-num-err', e.code)); rr.push(5);
```

### misc.mjs

```js
import path from 'node:path';
import util from 'node:util';
import { EventEmitter, once } from 'node:events';
import assert from 'node:assert';
import qs from 'node:querystring';
import { StringDecoder } from 'node:string_decoder';
const t = (n, f) => { try { console.log(n, JSON.stringify(f())); } catch (e) { console.log(n, 'THROW', e.name, e.code, e.message.split('\n')[0]); } };
t('path', () => [path.join('/a/b', '../c', './d'), path.resolve('/x', 'y', '..'), path.relative('/a/b/c', '/a/d'), path.parse('/home/u/f.tar.gz'), path.win32.join('C:\\a', '..\\b'), path.normalize('a//b/../c/'), path.extname('.bashrc'), path.basename('/a/b.js', '.js'), path.format({ dir: '/x', name: 'n', ext: 'e' })]);
t('path-bad', () => path.join(null));
t('matchesGlob', () => path.matchesGlob('a/b.js', '**/*.js'));
t('format', () => [util.format('%s %d %i %f %j %o %O %%', 'a', '42.5', '42.5', '1.5', { a: 1 }, [1], { b: 2 }), util.format('%s', Symbol('s')), util.format(1, 2, 'x')]);
t('inspect', () => [util.inspect({ a: [1, { b: new Map([[1, 2]]) }], s: new Set([1]), d: new Date(0), r: /x/g, f() {}, [Symbol('k')]: 1 }, { depth: 0 }), util.inspect('str'), util.inspect([1, , 3]), util.inspect({ a: { b: { c: { d: 1 } } } })]);
t('isDeepStrictEqual', () => [util.isDeepStrictEqual({ a: [1] }, { a: [1] }), util.isDeepStrictEqual(new Set([1]), new Set(['1'])), util.isDeepStrictEqual(NaN, NaN), util.isDeepStrictEqual([0], [-0])]);
t('types', () => [util.types.isPromise(Promise.resolve()), util.types.isRegExp(/x/), util.types.isTypedArray(new Uint8Array())]);
t('promisify', () => typeof util.promisify((cb) => cb(null, 1)));
t('parseArgs', () => util.parseArgs({ args: ['-f', '--bar', 'b', 'pos'], options: { foo: { type: 'boolean', short: 'f' }, bar: { type: 'string' } }, allowPositionals: true }));
t('parseArgs-bad', () => util.parseArgs({ args: ['--zz'], options: {} }));
t('styleText', () => util.styleText('red', 'x', { validateStream: false }));
const e = new EventEmitter(); const seen = [];
e.on('x', (a) => seen.push('on' + a)); e.prependListener('x', () => seen.push('pre')); e.once('x', () => seen.push('once'));
e.emit('x', 1); e.emit('x', 2);
t('events', () => [seen, e.listenerCount('x'), e.eventNames()]);
t('emit-error', () => new EventEmitter().emit('error', new Error('unhandled')));
t('emit-error-nonerr', () => new EventEmitter().emit('error', 'str'));
t('maxlisteners', () => { const x = new EventEmitter(); x.setMaxListeners(1); x.on('a', () => {}); x.on('a', () => {}); return x.listenerCount('a'); });
t('assert-deep', () => assert.deepStrictEqual({ a: 1, b: [1, 2] }, { a: 1, b: [1, 3] }));
t('assert-eq', () => assert.strictEqual(1, 2));
t('assert-throws', () => assert.throws(() => { throw new TypeError('x'); }, RangeError));
t('assert-ok', () => assert.ok(0));
t('qs', () => [qs.parse('a=1&a=2&b=%20c&d'), qs.stringify({ a: [1, 2], b: 'x y', c: null }), qs.escape('a b&'), qs.parse('a:1;b:2', ';', ':')]);
t('sd', () => { const d = new StringDecoder('utf8'); return [d.write(Buffer.from([0xe2, 0x82])), d.write(Buffer.from([0xac])), d.end(Buffer.from([0xe2]))]; });
once(e, 'y').then(v => console.log('once', JSON.stringify(v))); e.emit('y', 7, 8);
process.on('exit', (c) => console.log('exit', c));
```

### cs.mjs

```js
import crypto from 'node:crypto';
const a = crypto.createHash('shake128', { outputLength: 8 }).update('x').digest('hex');
let b; try { b = crypto.createHash('shake128', { outputLength: 8, customization: 'Email Signature' }).update('x').digest('hex'); } catch (e) { b = 'THROW ' + e.code; }
let c; try { c = crypto.createHash('sha256', { customization: 'z' }).update('x').digest('hex').slice(0, 8); } catch (e) { c = 'THROW ' + e.code; }
console.log(a, b, a === b, c);
```
