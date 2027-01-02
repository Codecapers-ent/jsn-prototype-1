//
// The built-in Node.js modules jsn gives, such as node:path, which a program imports as
// `node:<name>` or by the bare name. Every module is a native module, described here by its
// exports and dependencies and implemented in Zig in the runtime
// (src/runtime/builtins/node-modules.zig), which native-module.zig turns into a module the
// linker links like any other. Embedded JavaScript is banned by CLAUDE.md, so no module
// carries JavaScript source. The executable holds only the built-in modules the program uses
// and runs them as machine code. docs/node-modules.md explains how they work.
//

const std = @import("std");

const assert = std.debug.assert;

//
// A built-in module implemented in Zig in the runtime: the names it exports, in the order its
// cells are made, and the specifiers of the modules it depends on, which the runtime evaluates
// before it and whose exports its implementation reads. The runtime tells native modules apart
// by their module path, so a description here and an implementation there must agree on the
// exports and the order of the dependencies.
//
pub const NativeModule = struct {
    exports: []const []const u8,
    dependencies: []const []const u8,
    //
    // The mask of the modules that define globals a program importing this module also holds,
    // as a JavaScript module naming those globals would: the modules of the globals its runtime
    // code reads by name, as through node_shared.read_global(rt, "Buffer"), which node's
    // JavaScript reads as globals too. node:timers reads only its own functions from the global
    // object, which the runtime makes, so it needs no bit.
    //
    global_modules: u64 = 0,
    //
    // The runtime function the module's body calls to fill its export cells: its own,
    // jsn_native_module_evaluate: and its module path, which native_of sets, so an executable
    // holds only the implementations of the modules its program loads (docs/tree-shaking.md).
    // The default, the runtime function that finds the implementation by path, is for a
    // description made in a test.
    //
    entry: []const u8 = "jsn_native_module_evaluate",
};

//
// One built-in module: its name without the `node:` scheme, such as `path/posix`, whether it
// is internal (a part of jsn's own machinery, such as the CommonJS loader, which only the
// built-in modules and the source the compiler writes around a CommonJS module can import, by
// its `node:` path alone), and its native description.
//
pub const NodeModule = struct {
    name: []const u8,
    is_internal: bool = false,
    native: NativeModule,
};

//
// The names node:path/posix and node:path/win32 export: the half itself as the default export
// and under its own name, and each of its functions and properties as a named export. The two
// modules export the same names, since each half holds the other.
//
const path_half_exports = [_][]const u8{
    "default", "resolve", "normalize", "isAbsolute", "join", "relative", "toNamespacedPath",
    "dirname", "basename", "extname", "format", "parse", "matchesGlob", "sep", "delimiter",
    "posix", "win32",
};

//
// The names node:util/types exports: the checks object as the default export and each check as
// a named export, in the order the default object holds them. isNativeError is left out, as
// node deprecates it (DEP0197).
//
const util_types_exports = [_][]const u8{
    "default", "isArgumentsObject", "isArrayBuffer", "isAsyncFunction", "isBigIntObject",
    "isBooleanObject", "isDate", "isExternal", "isGeneratorFunction", "isGeneratorObject",
    "isMap", "isMapIterator", "isModuleNamespaceObject", "isNumberObject", "isPromise",
    "isProxy", "isRegExp", "isSet", "isSetIterator", "isSharedArrayBuffer", "isStringObject",
    "isSymbolObject", "isWeakMap", "isWeakSet", "isAnyArrayBuffer", "isBoxedPrimitive",
    "isArrayBufferView", "isDataView", "isTypedArray", "isUint8Array", "isUint8ClampedArray",
    "isUint16Array", "isUint32Array", "isInt8Array", "isInt16Array", "isInt32Array",
    "isFloat16Array", "isFloat32Array", "isFloat64Array", "isBigInt64Array",
    "isBigUint64Array", "isKeyObject", "isCryptoKey",
};

//
// The names node:process exports: the process itself as the default export, the names
// destructured from it, and the EventEmitter methods as wrappers, in the order the
// JavaScript module listed them.
//
const process_exports = [_][]const u8{
    "default", "abort", "addUncaughtExceptionCaptureCallback", "allowedNodeEnvironmentFlags",
    "arch", "argv", "argv0", "availableMemory", "chdir", "config", "constrainedMemory", "cpuUsage",
    "cwd", "debugPort", "emitWarning", "env", "execArgv", "execPath", "execve", "exit", "exitCode",
    "features", "finalization", "getActiveResourcesInfo", "getBuiltinModule", "getegid", "geteuid",
    "getgid", "getgroups", "getuid", "hasUncaughtExceptionCaptureCallback", "hrtime", "initgroups",
    "kill", "loadEnvFile", "memoryUsage", "nextTick", "openStdin", "pid", "platform", "ppid", "ref",
    "release", "report", "resourceUsage", "setSourceMapsEnabled",
    "setUncaughtExceptionCaptureCallback", "setegid", "seteuid", "setgid", "setgroups", "setuid",
    "sourceMapsEnabled", "stderr", "stdin", "stdout", "threadCpuUsage", "title", "umask", "unref",
    "uptime", "version", "versions",
};

//
// The names node:internal/buffer-binding exports, in the order its JavaScript module
// exported them: what node's buffer modules read from internalBinding('buffer') and
// internal/util.
//
const buffer_binding_exports = [_][]const u8{
    "encodingsMap", "kMaxLength", "kStringMaxLength", "kIsEncodingSymbol",
    "customInspectSymbol", "atob", "btoa", "normalizeEncoding", "lazyDOMException",
    "utf8Slice", "ucs2Slice", "latin1Slice", "asciiSlice", "base64Slice",
    "base64urlSlice", "hexSlice", "utf8WriteStatic", "ucs2Write", "latin1WriteStatic",
    "asciiWriteStatic", "base64Write", "base64urlWrite", "hexWrite", "byteLengthUtf8",
    "stringLengthUtf8", "isUtf8", "isAscii", "isLatin1", "byteLengthUtf8Fast", "compare",
    "compareOffset", "copy", "fill", "indexOfBuffer", "indexOfNumber", "indexOfString",
    "swap16", "swap32", "swap64", "createUnsafeArrayBuffer", "arrayBufferAlignedOffset",
    "setDetachKey", "ALL_PROPERTIES", "ONLY_ENUMERABLE", "getOwnNonIndexProperties",
};

//
// The names node:path exports: the platform half as the default export, its functions and
// properties as named exports, and both halves under their own names.
//
const path_exports = [_][]const u8{
    "default", "resolve", "normalize", "isAbsolute", "join", "relative",
    "toNamespacedPath", "dirname", "basename", "extname", "format", "parse",
    "matchesGlob", "sep", "delimiter", "win32", "posix",
};

//
// The names node:assert and node:assert/strict export: the assert function as the
// default export and each method and class as a named export.
//
const assert_exports = [_][]const u8{
    "default", "Assert", "AssertionError", "deepEqual", "deepStrictEqual",
    "doesNotMatch", "doesNotReject", "doesNotThrow", "equal", "fail", "ifError",
    "match", "notDeepEqual", "notDeepStrictEqual", "notEqual", "notStrictEqual",
    "ok", "partialDeepStrictEqual", "rejects", "strict", "strictEqual", "throws",
};

//
// The names node:os exports: the operating system object as the default export and
// each of its properties as a named export, in the order the object holds them.
//
const os_exports = [_][]const u8{
    "default",    "arch",       "availableParallelism", "cpus",
    "endianness", "freemem",    "getPriority",          "homedir",
    "hostname",   "loadavg",    "networkInterfaces",    "platform",
    "release",    "setPriority", "tmpdir",              "totalmem",
    "type",       "userInfo",   "uptime",               "version",
    "machine",    "constants",  "EOL",                  "devNull",
};

//
// The names node:url exports: the module object as the default export and each of
// its properties as a named export, in the order the object holds them. The legacy
// Url, parse, resolve and resolveObject are left out, as node deprecates them
// (DEP0156 and DEP0169).
//
const url_exports = [_][]const u8{
    "default", "URL", "URLPattern", "URLSearchParams", "domainToASCII",
    "domainToUnicode", "pathToFileURL", "fileURLToPath", "fileURLToPathBuffer",
    "format", "urlToHttpOptions",
};

//
// The names node:console exports: the global console as the default export and each of
// its methods, the Console class and the inspector methods as a named export, in the
// order the global console holds them.
//
const console_exports = [_][]const u8{
    "default", "log", "info", "debug", "warn", "error", "dir", "time", "timeEnd",
    "timeLog", "trace", "assert", "clear", "count", "countReset", "group", "groupEnd",
    "table", "dirxml", "groupCollapsed", "Console", "profile", "profileEnd", "timeStamp",
    "context", "createTask",
};

//
// The names node:stream exports: the Stream constructor as the default export and
// each class and helper as a named export, in the order the constructor holds
// them.
//
const stream_exports = [_][]const u8{
    "default", "isDestroyed", "isDisturbed", "isErrored", "isReadable",
    "isWritable", "Readable", "Writable", "Duplex", "Transform", "PassThrough",
    "duplexPair", "pipeline", "addAbortSignal", "finished", "destroy", "compose",
    "setDefaultHighWaterMark", "getDefaultHighWaterMark", "promises", "Stream",
    "_isArrayBufferView", "_isUint8Array", "_uint8ArrayToBuffer",
};

//
// The names node:stream/consumers exports, in the order its object holds them.
//
const stream_consumers_exports = [_][]const u8{
    "default", "arrayBuffer", "blob", "buffer", "bytes", "text", "json",
};

//
// The names node:internal/globals/web-streams exports: the web stream and Blob
// classes, and the object URL functions node:url and node:buffer give.
//
const web_stream_exports = [_][]const u8{
    "ReadableStream", "ReadableStreamDefaultReader", "ReadableStreamBYOBReader",
    "ReadableStreamBYOBRequest", "ReadableByteStreamController",
    "ReadableStreamDefaultController", "WritableStream", "WritableStreamDefaultWriter",
    "WritableStreamDefaultController", "TransformStream",
    "TransformStreamDefaultController", "ByteLengthQueuingStrategy",
    "CountQueuingStrategy", "TextEncoderStream", "TextDecoderStream", "Blob", "File",
    "CompressionStream", "DecompressionStream",
    "createObjectURL", "revokeObjectURL", "resolveObjectURL",
};

//
// The global names node:internal/globals/web-streams defines.
//
const web_stream_global_names = [_][]const u8{
    "ReadableStream", "ReadableStreamDefaultReader", "ReadableStreamBYOBReader",
    "ReadableStreamBYOBRequest", "ReadableByteStreamController",
    "ReadableStreamDefaultController", "WritableStream", "WritableStreamDefaultWriter",
    "WritableStreamDefaultController", "TransformStream",
    "TransformStreamDefaultController", "ByteLengthQueuingStrategy",
    "CountQueuingStrategy", "TextEncoderStream", "TextDecoderStream", "Blob", "File",
    "CompressionStream", "DecompressionStream",
};

//
// The names node:stream/web exports, in the order its object holds them.
//
const stream_web_exports = [_][]const u8{
    "default", "ReadableStream", "ReadableStreamTee", "ReadableStreamDefaultReader",
    "ReadableStreamBYOBReader", "ReadableStreamBYOBRequest",
    "ReadableByteStreamController", "ReadableStreamDefaultController",
    "TransformStream", "TransformStreamDefaultController", "WritableStream",
    "WritableStreamDefaultWriter", "WritableStreamDefaultController",
    "ByteLengthQueuingStrategy", "CountQueuingStrategy", "TextEncoderStream",
    "TextDecoderStream", "CompressionStream", "DecompressionStream",
};

//
// The names node:fs exports: the module object as the default export and each of
// its functions, classes, constants and promises object as a named export, in
// the order the module object holds them. fs.exists is left out, as node
// deprecates it (DEP0013).
//
const fs_exports = [_][]const u8{
    "default", "appendFile", "appendFileSync", "access", "accessSync", "chown",
    "chownSync", "chmod", "chmodSync", "close", "closeSync", "copyFile",
    "copyFileSync", "cp", "cpSync", "createReadStream", "createWriteStream",
    "existsSync", "fchown", "fchownSync", "fchmod", "fchmodSync", "fdatasync",
    "fdatasyncSync", "fstat", "fstatSync", "fsync", "fsyncSync", "ftruncate",
    "ftruncateSync", "futimes", "futimesSync", "glob", "globSync", "lchown",
    "lchownSync", "lchmod", "lchmodSync", "link", "linkSync", "lstat", "lstatSync",
    "lutimes", "lutimesSync", "mkdir", "mkdirSync", "mkdtemp", "mkdtempSync",
    "mkdtempDisposableSync", "mkstemp", "mkstempSync", "open", "openSync",
    "openAsBlob", "openAsBlobSync", "readdir", "readdirSync", "read", "readSync",
    "readv", "readvSync", "readFile", "readFileSync", "readlink", "readlinkSync",
    "realpath", "realpathSync", "rename", "renameSync", "rm", "rmSync", "rmdir",
    "rmdirSync", "stat", "statfs", "statSync", "statfsSync", "symlink",
    "symlinkSync", "truncate", "truncateSync", "unwatchFile", "unlink",
    "unlinkSync", "utimes", "utimesSync", "watch", "watchFile", "writeFile",
    "writeFileSync", "write", "writeSync", "writev", "writevSync", "Dirent",
    "Stats", "ReadStream", "WriteStream", "FileReadStream", "FileWriteStream",
    "Utf8Stream", "_toUnixTimestamp", "Dir", "opendir", "opendirSync", "constants",
    "promises",
};

//
// The names node:crypto exports: the module object as the default export and
// each of its functions, classes and objects as a named export, in the order
// the module object holds them. The deprecated fips, prng, pseudoRandomBytes
// and rng are left out (DEP0093, DEP0115, DEP0116).
//
const crypto_exports = [_][]const u8{
    "default", "argon2", "argon2Sync", "checkPrime", "checkPrimeSync",
    "createCipheriv", "createDecipheriv", "createDiffieHellman",
    "createDiffieHellmanGroup", "createECDH", "createHash", "createHmac",
    "createMac", "createPrivateKey", "createPublicKey", "createSecretKey",
    "createSign", "createVerify", "diffieHellman", "generatePrime",
    "generatePrimeSync", "getCiphers", "getCipherInfo", "getCurves",
    "getDiffieHellman", "getHashes", "getMacs", "hkdf", "hkdfSync",
    "parsePKCS12", "pbkdf2", "pbkdf2Sync", "generateKeyPair",
    "generateKeyPairSync", "generateKey", "generateKeySync", "privateDecrypt",
    "privateEncrypt", "publicDecrypt", "publicEncrypt", "randomBytes",
    "randomFill", "randomFillSync", "randomInt", "randomUUID", "randomUUIDv7",
    "scrypt", "scryptSync", "sign", "setEngine", "timingSafeEqual", "getFips",
    "setFips", "verify", "hash", "encapsulate", "decapsulate", "Certificate",
    "Cipheriv", "Decipheriv", "DiffieHellman", "DiffieHellmanGroup", "ECDH",
    "Hash", "Hmac", "KeyObject", "Sign", "Verify", "X509Certificate",
    "secureHeapUsed", "constants", "webcrypto", "subtle", "getRandomValues",
};

//
// The names node:fs/promises exports: the promises object as the default export
// and each of its functions and its constants as a named export, in the order
// the promises object holds them.
//
const fs_promises_exports = [_][]const u8{
    "default", "access", "copyFile", "cp", "glob", "open", "opendir", "rename",
    "truncate", "rm", "rmdir", "mkdir", "readdir", "readlink", "symlink", "lstat",
    "stat", "statfs", "link", "unlink", "chmod", "lchmod", "lchown", "chown",
    "utimes", "lutimes", "realpath", "mkdtemp", "mkdtempDisposable", "mkstemp",
    "writeFile", "appendFile", "readFile", "watch", "constants",
};

//
// The names node:net exports: the module object as the default export and
// each of its functions and classes as a named export, in the order the
// module object holds them.
//
const net_exports = [_][]const u8{
    "default", "_createServerHandle", "_normalizeArgs", "_TransferredBoundSocket",
    "BlockList", "SocketAddress", "BoundSocket", "connect", "createConnection",
    "createServer", "isIP", "isIPv4", "isIPv6", "Server", "Socket", "Stream",
    "getDefaultAutoSelectFamily", "setDefaultAutoSelectFamily",
    "getDefaultAutoSelectFamilyAttemptTimeout",
    "setDefaultAutoSelectFamilyAttemptTimeout",
};

//
// The names node:zlib exports: the module object as the default export and
// each of its functions, classes and objects as a named export, in the order
// the module object holds them.
//
const zlib_exports = [_][]const u8{
    "default", "crc32", "crc32c", "Deflate", "Inflate", "Gzip", "Gunzip",
    "DeflateRaw", "InflateRaw", "Unzip", "BrotliCompress", "BrotliDecompress",
    "ZstdCompress", "ZstdDecompress", "deflate", "deflateSync", "gzip",
    "gzipSync", "deflateRaw", "deflateRawSync", "unzip", "unzipSync", "inflate",
    "inflateSync", "gunzip", "gunzipSync", "inflateRaw", "inflateRawSync",
    "brotliCompress", "brotliCompressSync", "brotliDecompress",
    "brotliDecompressSync", "zstdCompress", "zstdCompressSync",
    "zstdDecompress", "zstdDecompressSync", "createDeflate", "createInflate",
    "createDeflateRaw", "createInflateRaw", "createGzip", "createGunzip",
    "createUnzip", "createBrotliCompress", "createBrotliDecompress",
    "createZstdCompress", "createZstdDecompress", "constants", "codes",
    "ZipEntry", "ZipFile", "ZipBuffer", "createZipArchive",
    "createZipArchiveSync", "zipFiles", "getMaxZipContentSize",
    "setMaxZipContentSize",
};

const child_process_exports = [_][]const u8{
    "default", "_forkChild", "ChildProcess", "exec", "execFile", "execFileSync",
    "execSync", "fork", "spawn", "spawnSync",
};

//
// The names node:dns exports: the module object as the default export and
// each of its functions, classes and constants as a named export, in the
// order the module object holds them.
//
const dns_exports = [_][]const u8{
    "default", "lookup", "lookupService", "Resolver", "getDefaultResultOrder",
    "setDefaultResultOrder", "setServers", "ADDRCONFIG", "ALL", "V4MAPPED",
    "NODATA", "FORMERR", "SERVFAIL", "NOTFOUND", "NOTIMP", "REFUSED",
    "BADQUERY", "BADNAME", "BADFAMILY", "BADRESP", "CONNREFUSED", "TIMEOUT",
    "EOF", "FILE", "NOMEM", "DESTRUCTION", "BADSTR", "BADFLAGS", "NONAME",
    "BADHINTS", "NOTINITIALIZED", "LOADIPHLPAPI", "ADDRGETNETWORKPARAMS",
    "CANCELLED", "getServers", "resolve", "resolve4", "resolve6",
    "resolveAny", "resolveCaa", "resolveCname", "resolveMx", "resolveNaptr",
    "resolveNs", "resolvePtr", "resolveSoa", "resolveSrv", "resolveTlsa",
    "resolveTxt", "reverse", "promises",
};

//
// The names node:dns/promises exports, in the order its module object
// holds them: the dns names without the constants and promises itself.
//
const dns_promises_exports = [_][]const u8{
    "default", "lookup", "lookupService", "Resolver", "getDefaultResultOrder",
    "setDefaultResultOrder", "setServers", "NODATA", "FORMERR", "SERVFAIL",
    "NOTFOUND", "NOTIMP", "REFUSED", "BADQUERY", "BADNAME", "BADFAMILY",
    "BADRESP", "CONNREFUSED", "TIMEOUT", "EOF", "FILE", "NOMEM",
    "DESTRUCTION", "BADSTR", "BADFLAGS", "NONAME", "BADHINTS",
    "NOTINITIALIZED", "LOADIPHLPAPI", "ADDRGETNETWORKPARAMS", "CANCELLED",
    "getServers", "resolve", "resolve4", "resolve6", "resolveAny",
    "resolveCaa", "resolveCname", "resolveMx", "resolveNaptr", "resolveNs",
    "resolvePtr", "resolveSoa", "resolveSrv", "resolveTlsa", "resolveTxt",
    "reverse",
};

//
// The names node:sqlite exports: the module object as the default export and
// each class, the constants and backup as a named export, in the order the
// module object holds them.
//
const sqlite_exports = [_][]const u8{
    "default", "Database", "DatabaseSync", "Statement",
    "StatementSync", "Session", "constants", "backup",
};

//
// The names node:http exports: the module object as the default export and
// each of its classes, functions and values as a named export, in the order
// the module object holds them.
//
const http_exports = [_][]const u8{
    "default", "_connectionListener", "METHODS", "STATUS_CODES", "Agent",
    "ClientRequest", "IncomingMessage", "OutgoingMessage", "Server",
    "ServerResponse", "createServer", "isValidHeaderName",
    "isValidHeaderValue", "validateHeaderName", "validateHeaderValue", "get",
    "request", "setMaxIdleHTTPParsers", "setGlobalProxyFromEnv",
    "websocketMask", "websocketUnmask", "maxHeaderSize", "globalAgent",
    "WebSocket", "CloseEvent", "MessageEvent",
};

//
// The names node:https exports: the module object as the default export and
// each of its classes and functions as a named export, in the order the
// module object holds them.
//
const https_exports = [_][]const u8{
    "default", "Agent", "globalAgent", "Server", "createServer", "get",
    "request",
};

//
// Every built-in module, by name.
//
pub const modules = [_]NodeModule{
    .{ .name = "async_hooks", .native = .{ .exports = &.{ "default", "AsyncLocalStorage", "createHook", "executionAsyncId", "triggerAsyncId", "executionAsyncResource", "asyncWrapProviders", "AsyncResource" }, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "assert", .native = .{ .exports = &assert_exports, .dependencies = &.{ "node:internal/errors", "node:internal/assert/myers_diff", "node:internal/util/comparisons", "node:internal/util/colors", "node:internal/util/types", "node:internal/globals/process" } } },
    .{ .name = "assert/strict", .native = .{ .exports = &assert_exports, .dependencies = &.{"node:assert"} } },
    .{ .name = "buffer", .native = .{ .exports = &.{ "default", "Buffer", "transcode", "isUtf8", "isAscii", "isLatin1", "kMaxLength", "kStringMaxLength", "btoa", "atob", "constants", "Blob", "resolveObjectURL", "File" }, .dependencies = &.{ "node:internal/primordials", "node:internal/buffer-binding", "node:util/types", "node:util", "node:internal/errors", "node:internal/buffer", "node:internal/globals/web-streams" } } },
    .{ .name = "diagnostics_channel", .native = .{ .exports = &.{ "default", "channel", "hasSubscribers", "subscribe", "tracingChannel", "unsubscribe", "boundedChannel", "Channel", "BoundedChannel" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/process" } } },
    .{ .name = "child_process", .native = .{ .exports = &child_process_exports, .dependencies = &.{ "node:internal/errors", "node:buffer", "node:stream", "node:events", "node:internal/globals/process", "node:url" }, .global_modules = global_module_mask("Buffer") } },
    // node:cluster: the primary's half or the worker's, as NODE_UNIQUE_ID picks, which
    // forks its workers through node:child_process. Its exports are both halves' keys.
    .{ .name = "cluster", .native = .{ .exports = &.{ "default", "isWorker", "isPrimary", "Worker", "workers", "settings", "SCHED_NONE", "SCHED_RR", "schedulingPolicy", "setupPrimary", "fork", "disconnect", "worker", "_setupWorker", "_getServer" }, .dependencies = &.{ "node:internal/errors", "node:events", "node:child_process", "node:internal/globals/process", "node:path" }, .global_modules = global_module_mask("Buffer") } },
    .{ .name = "console", .native = .{ .exports = &console_exports, .dependencies = &.{} } },
    .{ .name = "crypto", .native = .{ .exports = &crypto_exports, .dependencies = &.{ "node:internal/globals/crypto", "node:buffer", "node:stream", "node:internal/globals/process" }, .global_modules = global_module_mask("Buffer") } },
    .{ .name = "dgram", .native = .{ .exports = &.{ "default", "createSocket", "Socket" }, .dependencies = &.{ "node:internal/errors", "node:events", "node:buffer", "node:internal/buffer", "node:internal/util/types", "node:internal/globals/process", "node:net", "node:dns", "node:util", "node:diagnostics_channel" } } },
    .{ .name = "dns", .native = .{ .exports = &dns_exports, .dependencies = &.{ "node:internal/errors", "node:buffer", "node:internal/globals/process" } } },
    .{ .name = "dns/promises", .native = .{ .exports = &dns_promises_exports, .dependencies = &.{ "node:internal/errors", "node:buffer", "node:internal/globals/process" } } },
    .{ .name = "internal/fixed_queue", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{} } },
    .{ .name = "events", .native = .{ .exports = &.{ "default", "EventEmitter", "EventEmitterAsyncResource", "errorMonitor", "captureRejectionSymbol", "getEventListeners", "listenerCount", "getMaxListeners", "setMaxListeners", "once", "on", "addAbortListener", "init", "usingDomains", "captureRejections", "defaultMaxListeners" }, .dependencies = &.{ "node:internal/errors", "node:async_hooks", "node:internal/fixed_queue" }, .global_modules = global_module_mask("EventTarget") | global_module_mask("process") } },
    .{ .name = "internal/assert/myers_diff", .is_internal = true, .native = .{ .exports = &.{ "myersDiff", "printMyersDiff", "printSimpleMyersDiff" }, .dependencies = &.{ "node:internal/errors", "node:internal/util/colors" } } },
    .{ .name = "internal/buffer", .is_internal = true, .native = .{ .exports = &.{ "FastBuffer", "addBufferPrototypeMethods", "alignmentPadding", "markAsUntransferable", "isMarkedAsUntransferable", "createUnsafeBuffer", "createUnsafeAlignedBuffer", "readUInt16BE", "readUInt32BE", "hexSlice", "asciiWrite", "latin1Write", "utf8Write" }, .dependencies = &.{ "node:internal/primordials", "node:internal/buffer-binding", "node:internal/errors", "node:util/types" } } },
    .{ .name = "internal/buffer-binding", .is_internal = true, .native = .{ .exports = &buffer_binding_exports, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "internal/commonjs", .is_internal = true, .native = .{ .exports = &.{ "registerRequires", "builtinModules", "Module", "nodeModulePaths", "default", "isBuiltin", "createRequire", "registerWorkers" }, .dependencies = &.{"node:path"} } },
    .{ .name = "internal/encoding", .is_internal = true, .native = .{ .exports = &.{ "getEncodingFromLabel", "getUtf8Decoder", "TextDecoder", "TextEncoder" }, .dependencies = &.{ "node:internal/buffer", "node:internal/errors", "node:internal/encoding/single-byte", "node:internal/encoding/util", "node:internal/util/types" } } },
    .{ .name = "internal/encoding/single-byte", .is_internal = true, .native = .{ .exports = &.{ "isSinglebyteEncoding", "createSinglebyteDecoder", "getEncoding" }, .dependencies = &.{ "node:internal/buffer-binding", "node:internal/buffer", "node:internal/errors" } } },
    .{ .name = "internal/encoding/util", .is_internal = true, .native = .{ .exports = &.{ "unfinishedBytesUtf8", "mergePrefixUtf8" }, .dependencies = &.{} } },
    .{ .name = "internal/errors", .is_internal = true, .native = .{ .exports = &.{ "describeReceived", "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE", "ERR_UNHANDLED_ERROR", "ERR_MISSING_ARGS", "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR", "ERR_ENCODING_NOT_SUPPORTED", "ERR_ENCODING_INVALID_ENCODED_DATA", "ERR_FALSY_VALUE_REJECTION", "ERR_INVALID_MIME_SYNTAX", "ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", "ERR_PARSE_ARGS_UNKNOWN_OPTION", "ERR_THROTTLED", "ERR_BUFFER_OUT_OF_BOUNDS", "ERR_INVALID_BUFFER_SIZE", "ERR_INVALID_STATE", "genericNodeError", "validateBuffer", "ERR_UNKNOWN_ENCODING", "AbortError", "validateNumber", "validateInteger", "validateString", "validateOneOf", "validateArray", "validateStringArray", "validateBooleanArray", "validateUnion", "validateBoolean", "validateFunction", "kValidateObjectNone", "kValidateObjectAllowNullable", "kValidateObjectAllowArray", "kValidateObjectAllowFunction", "kValidateObjectAllowObjects", "kValidateObjectAllowObjectsAndNull", "validateObject", "validateAbortSignal", "validateThisInternalField", "validateUint32", "isErrorStackTraceLimitWritable", "kEnhanceStackBeforeInspector", "ERR_INVALID_RETURN_VALUE", "ERR_CONSTRUCT_CALL_REQUIRED", "ERR_AMBIGUOUS_ARGUMENT", "ERR_PERFORMANCE_INVALID_TIMESTAMP", "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", "inspect", "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION", "ERR_TRACE_EVENTS_CATEGORY_REQUIRED", "ERR_WORKER_MESSAGING_ERRORED", "ERR_WORKER_MESSAGING_FAILED", "ERR_WORKER_MESSAGING_SAME_THREAD", "ERR_WORKER_MESSAGING_TIMEOUT", "ERR_SOCKET_ALREADY_BOUND", "ERR_SOCKET_BAD_BUFFER_SIZE", "ERR_SOCKET_BAD_PORT", "ERR_SOCKET_BAD_TYPE", "ERR_SOCKET_DGRAM_IS_CONNECTED", "ERR_SOCKET_DGRAM_NOT_CONNECTED", "ERR_SOCKET_DGRAM_NOT_RUNNING", "ERR_IP_BLOCKED", "ERR_INVALID_FD_TYPE", "ERR_INVALID_MODULE_SPECIFIER", "ERR_MODULE_NOT_FOUND", "ERR_UNSUPPORTED_DIR_IMPORT", "ERR_UNSUPPORTED_RESOLVE_REQUEST", "ERR_IPC_CHANNEL_CLOSED", "ERR_IPC_DISCONNECTED", "ERR_INVALID_HANDLE_TYPE", "ERR_WORKER_NOT_RUNNING", "ERR_WORKER_PATH", "ERR_WORKER_UNSERIALIZABLE_ERROR", "ERR_WORKER_INIT_FAILED", "ERR_WORKER_INVALID_EXEC_ARGV", "ERR_NOT_BUILDING_SNAPSHOT", "ERR_BUFFER_TOO_LARGE", "ERR_TRAILING_JUNK_AFTER_STREAM_END", "ERR_BROTLI_INVALID_PARAM", "ERR_ZSTD_INVALID_PARAM", "codes", "aggregateTwoErrors", "NodeAggregateError", "ConnResetException", "DNSException", "determineSpecificType", "ErrnoException", "ExceptionWithHostPort", "fatalExceptionStackEnhancers", "formatList", "hideStackFrames", "isStackOverflowError", "kIsNodeError", "SystemError", "uvErrmapGet", "UVException", "UVExceptionWithHostPort" }, .dependencies = &.{} } },
    .{ .name = "internal/globals/abort", .is_internal = true, .native = .{ .exports = &.{ "AbortController", "AbortSignal", "ClonedAbortSignal", "abortSignal", "aborted", "transferableAbortSignal", "transferableAbortController" }, .dependencies = &.{ "node:internal/globals/dom-exception", "node:internal/globals/event-target", "node:internal/errors", "node:events" } } },
    .{ .name = "internal/globals/buffer", .is_internal = true, .native = .{ .exports = &.{}, .dependencies = &.{"node:buffer"} } },
    .{ .name = "internal/globals/bun", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{ "node:internal/globals/process", "node:buffer", "node:url", "node:zlib", "node:internal/globals/web-streams", "node:internal/globals/fetch", "node:util", "node:crypto" } } },
    .{ .name = "internal/globals/crypto", .is_internal = true, .native = .{ .exports = &.{ "default", "Crypto", "SubtleCrypto", "CryptoKey", "sharedState" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/dom-exception", "node:internal/globals/buffer" } } },
    .{ .name = "internal/globals/clone", .is_internal = true, .native = .{ .exports = &.{"structuredClone"}, .dependencies = &.{ "node:internal/globals/dom-exception", "node:internal/errors" } } },
    .{ .name = "internal/globals/dom-exception", .is_internal = true, .native = .{ .exports = &.{ "default", "DOMException", "QuotaExceededError" }, .dependencies = &.{} } },
    .{ .name = "internal/globals/encoding", .is_internal = true, .native = .{ .exports = &.{}, .dependencies = &.{"node:internal/encoding"} } },
    // fetch, Headers, Request, Response, FormData and WebSocket: undici's, as node bundles it.
    .{ .name = "internal/globals/fetch", .is_internal = true, .native = .{ .exports = &.{ "Headers", "FormData", "Response", "Request", "fetch", "WebSocket" }, .dependencies = &.{ "node:internal/errors", "node:util", "node:internal/globals/web-streams", "node:stream", "node:stream/web", "node:internal/encoding", "node:internal/globals/url", "node:buffer", "node:assert", "node:events", "node:internal/globals/abort", "node:zlib", "node:http", "node:perf_hooks", "node:crypto", "node:net", "node:async_hooks", "node:diagnostics_channel", "node:querystring" } } },
    .{ .name = "internal/globals/event-target", .is_internal = true, .native = .{ .exports = &.{ "Event", "CustomEvent", "EventTarget", "NodeEventTarget", "defineEventHandler", "initEventTarget", "initNodeEventTarget", "kCreateEvent", "kNewListener", "kTrustEvent", "kRemoveListener", "kEvents", "kIsBeingDispatched", "kTarget", "kWeakHandler", "kResistStopPropagation", "isEventTarget", "ErrorEvent", "MessageEvent", "CloseEvent", "createFastMessageEvent" }, .dependencies = &.{ "node:internal/errors", "node:events", "node:internal/globals/process" } } },
    .{ .name = "internal/globals/messaging", .is_internal = true, .native = .{ .exports = &.{ "MessageChannel", "MessagePort", "BroadcastChannel", "NodeEventTarget", "markAsUncloneable", "moveMessagePortToContext", "receiveMessageOnPort" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/event-target", "node:internal/globals/dom-exception", "node:internal/globals/clone" } } },
    .{ .name = "internal/globals/navigator", .is_internal = true, .native = .{ .exports = &.{ "Navigator", "navigator", "Lock", "LockManager", "locks" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/dom-exception", "node:diagnostics_channel" } } },
    .{ .name = "internal/globals/performance", .is_internal = true, .native = .{ .exports = &.{ "Performance", "PerformanceEntry", "PerformanceMark", "PerformanceMeasure", "PerformanceObserver", "PerformanceObserverEntryList", "PerformanceResourceTiming", "monitorEventLoopDelay", "eventLoopUtilization", "timerify", "createHistogram", "createSlidingWindowHistogram", "importHistogram", "performance", "constants" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/event-target", "node:internal/globals/dom-exception", "node:internal/globals/clone", "node:internal/histogram" } } },
    .{ .name = "internal/globals/process", .is_internal = true, .native = .{ .exports = &.{ "default", "getSourceMapsSupport", "setSourceMapsSupport", "setGetStdin" }, .dependencies = &.{ "node:events", "node:internal/errors", "node:internal/process/warning", "node:internal/process/finalization" } } },
    .{ .name = "internal/globals/url", .is_internal = true, .native = .{ .exports = &.{ "URL", "URLPattern", "URLSearchParams" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/web-streams" } } },
    .{ .name = "internal/globals/webstorage", .is_internal = true, .native = .{ .exports = &.{"Storage"}, .dependencies = &.{ "node:internal/globals/dom-exception" } } },
    .{ .name = "internal/globals/web-streams", .is_internal = true, .native = .{ .exports = &web_stream_exports, .dependencies = &.{ "node:internal/errors", "node:internal/encoding", "node:internal/globals/abort" } } },
    .{ .name = "internal/histogram", .is_internal = true, .native = .{ .exports = &.{ "Histogram", "RecordableHistogram", "SlidingWindowHistogram", "ClonedHistogram", "ClonedRecordableHistogram", "isHistogram", "kDestroy", "kHandle", "kMaxInt64", "kSkipThrow", "createHistogram", "createSlidingWindowHistogram", "importHistogram", "validateHistogramOptions" }, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "internal/mime", .is_internal = true, .native = .{ .exports = &.{ "MIMEParams", "MIMEType" }, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "internal/primordials", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{} } },
    .{ .name = "internal/typescript-decorators", .is_internal = true, .native = .{ .exports = &.{ "prepare", "superclass", "checkSuperclass", "decorate", "initialize", "startInstance", "endInstance", "finishClass", "privateMethod", "privateGet", "privateSet" }, .dependencies = &.{} } },
    .{ .name = "internal/util/colors", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{} } },
    .{ .name = "internal/util/comparisons", .is_internal = true, .native = .{ .exports = &.{ "isDeepEqual", "isDeepStrictEqual", "isPartialStrictEqual" }, .dependencies = &.{ "node:internal/primordials", "node:internal/util/types" } } },
    .{ .name = "internal/util/debounce", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{ "node:internal/errors", "node:events", "node:timers" } } },
    .{ .name = "internal/util/diff", .is_internal = true, .native = .{ .exports = &.{"diff"}, .dependencies = &.{ "node:internal/errors", "node:internal/assert/myers_diff" } } },
    .{ .name = "internal/util/parse_args/parse_args", .is_internal = true, .native = .{ .exports = &.{"parseArgs"}, .dependencies = &.{ "node:internal/primordials", "node:internal/errors", "node:internal/util/parse_args/utils" }, .global_modules = global_module_mask("process") } },
    .{ .name = "internal/util/parse_args/utils", .is_internal = true, .native = .{ .exports = &.{ "findLongOptionForShort", "isLoneLongOption", "isLoneShortOption", "isLongOptionAndValue", "isOptionValue", "isOptionLikeValue", "isShortOptionAndValue", "isShortOptionGroup", "useDefaultValueOption", "objectGetOwn", "optionsGetOwn" }, .dependencies = &.{ "node:internal/primordials", "node:internal/errors" } } },
    .{ .name = "internal/util/throttle", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{ "node:internal/errors", "node:events", "node:timers" } } },
    .{ .name = "internal/util/types", .is_internal = true, .native = .{ .exports = &.{ "default", "isArgumentsObject", "isArrayBuffer", "isAsyncFunction", "isBigIntObject", "isBooleanObject", "isDate", "isExternal", "isGeneratorFunction", "isGeneratorObject", "isMap", "isMapIterator", "isModuleNamespaceObject", "isNativeError", "isNumberObject", "isPromise", "isProxy", "isRegExp", "isSet", "isSetIterator", "isSharedArrayBuffer", "isStringObject", "isSymbolObject", "isWeakMap", "isWeakSet", "isAnyArrayBuffer", "isBoxedPrimitive", "isArrayBufferView", "isDataView", "isTypedArray", "isUint8Array", "isUint8ClampedArray", "isUint16Array", "isUint32Array", "isInt8Array", "isInt16Array", "isInt32Array", "isFloat16Array", "isFloat32Array", "isFloat64Array", "isBigInt64Array", "isBigUint64Array", "isKeyObject", "isCryptoKey" }, .dependencies = &.{} } },
    .{ .name = "internal/process/finalization", .is_internal = true, .native = .{ .exports = &.{"createFinalization"}, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "internal/globals/stdin", .is_internal = true, .native = .{ .exports = &.{}, .dependencies = &.{ "node:internal/globals/process", "node:internal/errors", "node:buffer", "node:stream", "node:tty", "node:fs" } } },
    .{ .name = "internal/process/warning", .is_internal = true, .native = .{ .exports = &.{ "emitWarning", "emitWarningSync", "onWarning", "resetForSerialization" }, .dependencies = &.{ "node:internal/errors", "node:path" } } },
    .{ .name = "fs", .native = .{ .exports = &fs_exports, .dependencies = &.{ "node:internal/errors", "node:buffer", "node:stream", "node:events", "node:internal/globals/process", "node:url" }, .global_modules = global_module_mask("URL") | global_module_mask("ReadableStream") } },
    .{ .name = "fs/promises", .native = .{ .exports = &fs_promises_exports, .dependencies = &.{"node:fs"}, .global_modules = global_module_mask("URL") | global_module_mask("ReadableStream") } },
    .{ .name = "module", .native = .{ .exports = &.{ "default", "Module", "builtinModules", "createRequire", "isBuiltin", "getSourceMapsSupport", "setSourceMapsSupport", "syncBuiltinESMExports", "SourceMap", "findSourceMap", "constants", "enableCompileCache", "flushCompileCache", "getCompileCacheDir", "registerHooks", "findPackageJSON" }, .dependencies = &.{ "node:internal/commonjs", "node:internal/globals/process", "node:internal/errors", "node:os", "node:path" } } },
    .{ .name = "net", .native = .{ .exports = &net_exports, .dependencies = &.{ "node:internal/errors", "node:events", "node:buffer", "node:stream", "node:internal/globals/process" } } },
    .{ .name = "os", .native = .{ .exports = &os_exports, .dependencies = &.{ "node:internal/errors", "node:buffer" } } },
    .{ .name = "path", .native = .{ .exports = &path_exports, .dependencies = &.{} } },
    .{ .name = "path/posix", .native = .{ .exports = &path_half_exports, .dependencies = &.{"node:path"} } },
    .{ .name = "path/win32", .native = .{ .exports = &path_half_exports, .dependencies = &.{"node:path"} } },
    .{ .name = "perf_hooks", .native = .{ .exports = &.{ "default", "Performance", "PerformanceEntry", "PerformanceMark", "PerformanceMeasure", "PerformanceObserver", "PerformanceObserverEntryList", "PerformanceResourceTiming", "monitorEventLoopDelay", "eventLoopUtilization", "timerify", "createHistogram", "createSlidingWindowHistogram", "importHistogram", "performance", "constants" }, .dependencies = &.{"node:internal/globals/performance"} } },
    .{ .name = "readline", .native = .{ .exports = &.{ "default", "Interface", "clearLine", "clearScreenDown", "createInterface", "cursorTo", "emitKeypressEvents", "moveCursor", "promises" }, .dependencies = &.{ "node:internal/errors", "node:events", "node:buffer", "node:string_decoder", "node:stream" }, .global_modules = global_module_mask("process") } },
    .{ .name = "readline/promises", .native = .{ .exports = &.{ "default", "Interface", "Readline", "createInterface" }, .dependencies = &.{"node:readline"}, .global_modules = global_module_mask("process") } },
    .{ .name = "process", .native = .{ .exports = &process_exports, .dependencies = &.{"node:internal/globals/process"} } },
    .{ .name = "querystring", .native = .{ .exports = &.{ "default", "unescapeBuffer", "unescape", "escape", "stringify", "encode", "parse", "decode" }, .dependencies = &.{"node:buffer"} } },
    .{ .name = "stream", .native = .{ .exports = &stream_exports, .dependencies = &.{ "node:events", "node:internal/errors", "node:buffer", "node:string_decoder", "node:internal/globals/process", "node:internal/globals/web-streams" }, .global_modules = global_module_mask("AbortController") | global_module_mask("DOMException") } },
    .{ .name = "stream/consumers", .native = .{ .exports = &stream_consumers_exports, .dependencies = &.{"node:stream"}, .global_modules = global_module_mask("AbortController") | global_module_mask("DOMException") } },
    .{ .name = "stream/promises", .native = .{ .exports = &.{ "default", "finished", "pipeline" }, .dependencies = &.{"node:stream"}, .global_modules = global_module_mask("AbortController") | global_module_mask("DOMException") } },
    .{ .name = "stream/web", .native = .{ .exports = &stream_web_exports, .dependencies = &.{"node:internal/globals/web-streams"} } },
    .{ .name = "string_decoder", .native = .{ .exports = &.{ "default", "StringDecoder" }, .dependencies = &.{ "node:buffer", "node:internal/buffer-binding", "node:internal/errors" } } },
    .{ .name = "tty", .native = .{ .exports = &.{ "default", "isatty", "ReadStream", "WriteStream" }, .dependencies = &.{ "node:internal/errors", "node:stream", "node:buffer" }, .global_modules = global_module_mask("process") } },
    .{ .name = "timers", .native = .{ .exports = &.{ "default", "setTimeout", "clearTimeout", "setInterval", "clearInterval", "setImmediate", "clearImmediate", "promises" }, .dependencies = &.{"node:timers/promises"} } },
    .{ .name = "timers/promises", .native = .{ .exports = &.{ "default", "setTimeout", "setImmediate", "setInterval", "scheduler" }, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "util", .native = .{ .exports = &.{ "inspect", "format", "formatWithOptions", "stripVTControlCharacters", "styleText", "inherits", "callbackify", "promisify", "deprecate", "debuglog", "debug", "convertProcessSignalToExitCode", "getSystemErrorMap", "getSystemErrorName", "getSystemErrorMessage", "parseEnv", "isDeepStrictEqual", "isPartialDeepStrictEqual", "markPromiseAsHandled", "aborted", "transferableAbortSignal", "transferableAbortController", "types", "debounce", "throttle", "MIMEType", "MIMEParams", "parseArgs", "diff", "TextEncoder", "TextDecoder", "getCallSites", "setTraceSigInt", "_errnoException", "_exceptionWithHostPort", "default" }, .dependencies = &.{ "node:internal/errors", "node:util/types", "node:internal/util/comparisons", "node:internal/util/debounce", "node:internal/util/throttle", "node:internal/mime", "node:internal/util/parse_args/parse_args", "node:internal/util/diff", "node:timers", "node:internal/globals/abort", "node:internal/encoding" }, .global_modules = global_module_mask("process") } },
    .{ .name = "url", .native = .{ .exports = &url_exports, .dependencies = &.{ "node:internal/globals/url", "node:internal/errors", "node:buffer" } } },
    .{ .name = "util/types", .native = .{ .exports = &util_types_exports, .dependencies = &.{"node:internal/util/types"} } },
    // node:v8: the names of lib/v8.js jsn gives, in its module.exports order; the rest are
    // left out until they are done, as docs/v8.md lists.
    .{ .name = "v8", .native = .{ .exports = &.{ "default", "cachedDataVersionTag", "getHeapSnapshot", "getHeapStatistics", "getHeapSpaceStatistics", "getHeapCodeStatistics", "getCppHeapStatistics", "setFlagsFromString", "Serializer", "Deserializer", "DefaultSerializer", "DefaultDeserializer", "deserialize", "serialize", "writeHeapSnapshot", "promiseHooks", "queryObjects", "startupSnapshot", "GCProfiler", "isStringOneByteRepresentation" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/process", "node:buffer", "node:internal/buffer", "node:stream" } } },
    .{ .name = "test", .native = .{ .exports = &.{ "default", "expectFailure", "skip", "todo", "only", "after", "afterEach", "before", "beforeEach", "describe", "getTestContext", "it", "run", "suite", "test", "mock", "snapshot", "assert" }, .dependencies = &.{ "node:internal/errors", "node:assert/strict", "node:internal/globals/process", "node:util", "node:fs", "node:stream", "node:async_hooks", "node:os" }, .global_modules = global_module_mask("AbortController") | global_module_mask("performance") } },
    .{ .name = "sea", .native = .{ .exports = &.{ "default", "isSea", "getAsset", "getRawAsset", "getAssetAsBlob", "getAssetKeys" }, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "trace_events", .native = .{ .exports = &.{ "default", "createTracing", "getEnabledCategories" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/process" } } },
    // node:worker_threads: the main thread's or, in a Worker's process, the worker's, with
    // Worker, which runs each worker as a process of the same executable.
    .{ .name = "worker_threads", .native = .{ .exports = &.{ "default", "isInternalThread", "isMainThread", "MessagePort", "MessageChannel", "markAsUncloneable", "markAsUntransferable", "isMarkedAsUntransferable", "moveMessagePortToContext", "receiveMessageOnPort", "resourceLimits", "postMessageToThread", "threadId", "threadName", "SHARE_ENV", "Worker", "parentPort", "workerData", "BroadcastChannel", "setEnvironmentData", "getEnvironmentData", "locks" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/messaging", "node:internal/buffer", "node:internal/globals/navigator", "node:internal/globals/process", "node:events", "node:child_process", "node:internal/globals/clone", "node:url", "node:path", "node:diagnostics_channel" }, .global_modules = global_module_mask("Buffer") } },
    .{ .name = "sqlite", .native = .{ .exports = &sqlite_exports, .dependencies = &.{ "node:internal/errors", "node:url" }, .global_modules = global_module_mask("URL") } },
    .{ .name = "zlib", .native = .{ .exports = &zlib_exports, .dependencies = &.{ "node:internal/errors", "node:buffer", "node:stream", "node:fs", "node:internal/globals/process", "node:util/types" } } },
    // node:http's WebSocket is undici's, which node:internal/globals/fetch makes, so a program
    // that imports node:http holds that module too.
    .{ .name = "http", .native = .{ .exports = &http_exports, .dependencies = &.{ "node:internal/errors", "node:buffer", "node:stream", "node:events", "node:internal/globals/process", "node:net", "node:url" }, .global_modules = global_module_mask("WebSocket") } },
    .{ .name = "http2", .native = .{ .exports = &.{ "default", "connect", "constants", "createServer", "getDefaultSettings", "getPackedSettings", "getUnpackedSettings", "performServerHandshake", "sensitiveHeaders", "Http2ServerRequest", "Http2ServerResponse" }, .dependencies = &.{ "node:internal/errors", "node:events", "node:stream", "node:net", "node:buffer", "node:internal/buffer", "node:internal/globals/process", "node:url", "node:http", "node:diagnostics_channel", "node:fs", "node:util", "node:internal/util/types", "node:timers", "node:async_hooks", "node:fs/promises", "node:assert" } } },
    .{ .name = "https", .native = .{ .exports = &https_exports, .dependencies = &.{"node:http"} } },
};

//
// The prefix of the module path of every built-in module, and of the specifiers that name one.
//
pub const scheme = "node:";

//
// The start of the module path of every internal module that defines globals: a module that
// puts names such as EventTarget or atob on the global object when it runs. The runtime runs
// each one the program holds before its entry module.
//
pub const globals_prefix = scheme ++ "internal/globals/";

//
// A module that defines globals: its name without the `node:` scheme, and the global names it
// defines.
//
pub const GlobalModule = struct {
    name: []const u8,
    globals: []const []const u8,
};

//
// Every module that defines globals. A program holds one when one of its modules names one of
// its globals, or names globalThis or global, through which code can reach any of them. The
// bit of global_modules[i] in a mask is 1 << i.
//
pub const global_modules = [_]GlobalModule{
    .{ .name = "internal/globals/abort", .globals = &.{ "AbortController", "AbortSignal" } },
    .{ .name = "internal/globals/buffer", .globals = &.{ "Buffer", "atob", "btoa" } },
    .{ .name = "internal/globals/bun", .globals = &.{"Bun"} },
    .{ .name = "internal/globals/clone", .globals = &.{"structuredClone"} },
    .{ .name = "internal/globals/crypto", .globals = &.{ "crypto", "Crypto", "SubtleCrypto", "CryptoKey" } },
    .{ .name = "internal/globals/dom-exception", .globals = &.{ "DOMException", "QuotaExceededError" } },
    .{ .name = "internal/globals/encoding", .globals = &.{ "TextEncoder", "TextDecoder" } },
    .{ .name = "internal/globals/event-target", .globals = &.{ "Event", "EventTarget", "CustomEvent", "ErrorEvent", "MessageEvent", "CloseEvent" } },
    .{ .name = "internal/globals/fetch", .globals = &.{ "Headers", "FormData", "Response", "Request", "fetch", "WebSocket" } },
    .{ .name = "internal/globals/messaging", .globals = &.{ "MessageChannel", "MessagePort", "BroadcastChannel" } },
    .{ .name = "internal/globals/navigator", .globals = &.{ "navigator", "Navigator" } },
    .{ .name = "internal/globals/performance", .globals = &.{ "performance", "Performance", "PerformanceEntry", "PerformanceMark", "PerformanceMeasure", "PerformanceObserver", "PerformanceObserverEntryList", "PerformanceResourceTiming" } },
    .{ .name = "internal/globals/process", .globals = &.{"process"} },
    .{ .name = "internal/globals/url", .globals = &.{ "URL", "URLPattern", "URLSearchParams" } },
    .{ .name = "internal/globals/web-streams", .globals = &web_stream_global_names },
    .{ .name = "internal/globals/webstorage", .globals = &.{ "Storage", "sessionStorage", "localStorage" } },
    .{ .name = "internal/globals/stdin", .globals = &.{} },
};

//
// The names of the process object's properties that give process.stdin. A program holds
// node:internal/globals/stdin when one of its modules names one (names_standard_input in
// lower-module.zig).
//
pub const standard_input_names = [_][]const u8{ "stdin", "openStdin" };

//
// The bit of node:internal/globals/stdin in a mask over global_modules.
//
pub const standard_input_mask: u64 = 1 << (global_modules.len - 1);

//
// The path of node:internal/errors, which the compiler compiles into every program whose code
// calls `import()` or `import.source()`, for the runtime's import attribute checks to make
// node's errors with.
//
pub const internal_errors_path = "node:internal/errors";

//
// A mask with the bit of every module in global_modules.
//
pub const all_global_modules: u64 = (1 << global_modules.len) - 1;

//
// The mask of the modules that define a global, which code can reach through globalThis.
//
pub const all_globals_mask: u64 = all_global_modules & ~standard_input_mask;

//
// Returns the mask of the modules a program needs when its code names the global `name`: the
// bit of the module that defines it, every bit for globalThis and global, or 0 for a name none
// defines.
//
pub fn global_module_mask(name: []const u8) u64 {
    // The module table calls this at compile time for many names, each a search of every
    // module's globals.
    @setEvalBranchQuota(100_000);
    if (std.mem.eql(u8, name, "globalThis") or std.mem.eql(u8, name, "global")) {
        return all_globals_mask;
    }
    for (global_modules, 0..) |global_module, index| {
        for (global_module.globals) |global_name| {
            if (std.mem.eql(u8, global_name, name)) {
                return @as(u64, 1) << @intCast(index);
            }
        }
    }
    return 0;
}

//
// Returns the module path of global_modules[index], `node:` and its name.
//
pub fn global_module_path(index: usize) []const u8 {
    assert(index < global_modules.len);
    return global_paths[index];
}

//
// Returns whether the module at `path` is one that defines globals.
//
pub fn defines_globals(path: []const u8) bool {
    return std.mem.startsWith(u8, path, globals_prefix);
}

//
// The module path of each module in global_modules, in its order.
//
const global_paths = blk: {
    assert(global_modules.len <= 64);
    var result: [global_modules.len][]const u8 = undefined;
    for (global_modules, 0..) |global_module, index| {
        result[index] = scheme ++ global_module.name;
    }
    break :blk result;
};

//
// Returns the module path of the built-in module `specifier` names, `node:<name>`, when it
// names one: as `node:<name>`, or as the bare `<name>`. Returns null for any other specifier,
// such as a relative path, a bare name jsn has no module for, or `node:` with an unknown name.
// The result is a constant, owned by no one.
//
pub fn module_path(specifier: []const u8) ?[]const u8 {
    const name = if (std.mem.startsWith(u8, specifier, scheme))
        specifier[scheme.len..]
    else
        specifier;
    const index = index_of(name) orelse return null;
    if (modules[index].is_internal) {
        return null;
    }
    return paths[index];
}

//
// Returns the module path of the internal built-in module `specifier` names, which must be its
// whole `node:` path, such as `node:internal/commonjs`, or null when it names none.
//
pub fn internal_module_path(specifier: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, specifier, scheme)) {
        return null;
    }
    const index = index_of(specifier[scheme.len..]) orelse return null;
    if (!modules[index].is_internal) {
        return null;
    }
    return paths[index];
}

//
// Returns the native description of the built-in module at `path`, or null when `path` is not
// the module path of a built-in module.
//
pub fn native_of(path: []const u8) ?NativeModule {
    if (!is_builtin_path(path)) {
        return null;
    }
    const index = index_of(path[scheme.len..]) orelse return null;
    var native = modules[index].native;
    native.entry = entry_symbols[index];
    return native;
}

//
// The start of the name of each native module's runtime function, as src/runtime/exports.zig
// names them.
//
pub const entry_prefix = "jsn_native_module_evaluate:";

//
// The runtime function of each built-in module, in the order of `modules`.
//
pub const entry_symbols = blk: {
    var result: [modules.len][]const u8 = undefined;
    for (modules, 0..) |node_module, index| {
        result[index] = entry_prefix ++ scheme ++ node_module.name;
    }
    break :blk result;
};

//
// Returns whether `path`, a module path the compiler resolved, would be read as a built-in
// module: whether it starts with `node:`. A file whose relative path starts with `node:` must be
// named another way, which __compile_resolve_specifier does by keeping its leading `./`.
//
pub fn is_builtin_path(path: []const u8) bool {
    return std.mem.startsWith(u8, path, scheme);
}

//
// Returns the index in `modules` of the built-in module named `name`, without the scheme, or
// null.
//
pub fn index_of(name: []const u8) ?usize {
    for (modules, 0..) |node_module, index| {
        if (std.mem.eql(u8, node_module.name, name)) {
            assert(node_module.native.exports.len > 0 or node_module.is_internal);
            return index;
        }
    }
    return null;
}

//
// The module path of each built-in module, `node:` and its name, in the order of `modules`.
//
pub const paths = blk: {
    var result: [modules.len][]const u8 = undefined;
    for (modules, 0..) |node_module, index| {
        result[index] = scheme ++ node_module.name;
    }
    break :blk result;
};

test {
    _ = @import("node-modules.test.zig");
}
