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
    // as a JavaScript module naming those globals would. node:timers reads its functions from
    // the global object, as its JavaScript file did by destructuring globalThis, which names
    // every global, so its mask holds every bit.
    //
    global_modules: u64 = 0,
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
    "default",   "arch",        "cwd",         "emitWarning", "execArgv",
    "exit",      "features",    "hrtime",      "memoryUsage", "nextTick",
    "pid",       "platform",    "release",     "stderr",      "stdout",
    "title",     "uptime",      "version",     "versions",    "addListener",
    "emit",      "eventNames",  "getMaxListeners", "listenerCount", "listeners",
    "off",       "on",          "once",        "prependListener", "prependOnceListener",
    "rawListeners", "removeAllListeners", "removeListener", "setMaxListeners",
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
// Every built-in module, by name.
//
pub const modules = [_]NodeModule{
    .{ .name = "assert", .native = .{ .exports = &assert_exports, .dependencies = &.{ "node:internal/errors", "node:internal/assert/myers_diff", "node:internal/util/comparisons" } } },
    .{ .name = "assert/strict", .native = .{ .exports = &assert_exports, .dependencies = &.{"node:assert"} } },
    .{ .name = "buffer", .native = .{ .exports = &.{ "default", "Buffer", "transcode", "isUtf8", "isAscii", "isLatin1", "kMaxLength", "kStringMaxLength", "btoa", "atob", "constants" }, .dependencies = &.{ "node:internal/primordials", "node:internal/buffer-binding", "node:util/types", "node:util", "node:internal/errors", "node:internal/buffer" } } },
    .{ .name = "events", .native = .{ .exports = &.{ "default", "EventEmitter", "errorMonitor", "captureRejectionSymbol", "getEventListeners", "listenerCount", "getMaxListeners", "setMaxListeners", "once", "on", "addAbortListener", "init", "usingDomains", "captureRejections", "defaultMaxListeners" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/event-target" } } },
    .{ .name = "internal/assert/myers_diff", .is_internal = true, .native = .{ .exports = &.{ "myersDiff", "printMyersDiff", "printSimpleMyersDiff" }, .dependencies = &.{ "node:internal/errors", "node:internal/util/colors" } } },
    .{ .name = "internal/buffer", .is_internal = true, .native = .{ .exports = &.{ "FastBuffer", "addBufferPrototypeMethods", "alignmentPadding", "markAsUntransferable", "isMarkedAsUntransferable", "createUnsafeBuffer", "createUnsafeAlignedBuffer", "readUInt16BE", "readUInt32BE", "hexSlice", "asciiWrite", "latin1Write", "utf8Write" }, .dependencies = &.{ "node:internal/primordials", "node:internal/buffer-binding", "node:internal/errors", "node:util/types" } } },
    .{ .name = "internal/buffer-binding", .is_internal = true, .native = .{ .exports = &buffer_binding_exports, .dependencies = &.{ "node:internal/errors", "node:internal/globals/encoding" } } },
    .{ .name = "internal/commonjs", .is_internal = true, .native = .{ .exports = &.{ "registerRequires", "builtinModules", "Module", "nodeModulePaths", "default", "isBuiltin", "createRequire" }, .dependencies = &.{"node:path"} } },
    .{ .name = "internal/errors", .is_internal = true, .native = .{ .exports = &.{ "describeReceived", "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE", "ERR_UNHANDLED_ERROR", "ERR_MISSING_ARGS", "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR", "ERR_ENCODING_NOT_SUPPORTED", "ERR_ENCODING_INVALID_ENCODED_DATA", "ERR_FALSY_VALUE_REJECTION", "ERR_INVALID_MIME_SYNTAX", "ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", "ERR_PARSE_ARGS_UNKNOWN_OPTION", "ERR_THROTTLED", "ERR_BUFFER_OUT_OF_BOUNDS", "ERR_INVALID_BUFFER_SIZE", "ERR_INVALID_STATE", "genericNodeError", "validateBuffer", "ERR_UNKNOWN_ENCODING", "AbortError", "validateNumber", "validateInteger", "validateString", "validateOneOf", "validateArray", "validateStringArray", "validateBooleanArray", "validateUnion", "validateBoolean", "validateFunction", "kValidateObjectNone", "kValidateObjectAllowNullable", "kValidateObjectAllowArray", "kValidateObjectAllowFunction", "kValidateObjectAllowObjects", "validateObject", "validateAbortSignal", "ERR_INVALID_RETURN_VALUE", "ERR_CONSTRUCT_CALL_REQUIRED", "ERR_AMBIGUOUS_ARGUMENT", "inspect" }, .dependencies = &.{} } },
    .{ .name = "internal/globals/abort", .is_internal = true, .native = .{ .exports = &.{ "AbortSignal", "AbortController" }, .dependencies = &.{ "node:internal/globals/dom-exception", "node:internal/globals/event-target", "node:internal/errors" } } },
    .{ .name = "internal/globals/buffer", .is_internal = true, .native = .{ .exports = &.{}, .dependencies = &.{"node:buffer"} } },
    .{ .name = "internal/globals/clone", .is_internal = true, .native = .{ .exports = &.{"structuredClone"}, .dependencies = &.{ "node:internal/globals/dom-exception", "node:internal/errors" } } },
    .{ .name = "internal/globals/dom-exception", .is_internal = true, .native = .{ .exports = &.{ "default", "DOMException" }, .dependencies = &.{} } },
    .{ .name = "internal/globals/encoding", .is_internal = true, .native = .{ .exports = &.{ "TextEncoder", "TextDecoder", "btoa", "atob" }, .dependencies = &.{ "node:internal/globals/dom-exception", "node:internal/errors" } } },
    .{ .name = "internal/globals/event-target", .is_internal = true, .native = .{ .exports = &.{ "Event", "trustEvent", "CustomEvent", "targetListeners", "EventTarget" }, .dependencies = &.{ "node:internal/globals/dom-exception", "node:internal/errors" } } },
    .{ .name = "internal/globals/process", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{ "node:events", "node:internal/errors", "node:internal/warnings" } } },
    .{ .name = "internal/mime", .is_internal = true, .native = .{ .exports = &.{ "MIMEParams", "MIMEType" }, .dependencies = &.{"node:internal/errors"} } },
    .{ .name = "internal/primordials", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{} } },
    .{ .name = "internal/typescript-decorators", .is_internal = true, .native = .{ .exports = &.{ "prepare", "decorate", "initialize", "startInstance", "endInstance", "finishClass", "privateMethod", "privateGet", "privateSet" }, .dependencies = &.{} } },
    .{ .name = "internal/util/colors", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{} } },
    .{ .name = "internal/util/comparisons", .is_internal = true, .native = .{ .exports = &.{ "isDeepEqual", "isDeepStrictEqual", "isPartialStrictEqual" }, .dependencies = &.{ "node:internal/primordials", "node:internal/util/types" } } },
    .{ .name = "internal/util/debounce", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{ "node:internal/errors", "node:events", "node:timers" } } },
    .{ .name = "internal/util/diff", .is_internal = true, .native = .{ .exports = &.{"diff"}, .dependencies = &.{ "node:internal/errors", "node:internal/assert/myers_diff" } } },
    .{ .name = "internal/util/parse_args/parse_args", .is_internal = true, .native = .{ .exports = &.{"parseArgs"}, .dependencies = &.{ "node:internal/primordials", "node:internal/errors", "node:internal/util/parse_args/utils" } } },
    .{ .name = "internal/util/parse_args/utils", .is_internal = true, .native = .{ .exports = &.{ "findLongOptionForShort", "isLoneLongOption", "isLoneShortOption", "isLongOptionAndValue", "isOptionValue", "isOptionLikeValue", "isShortOptionAndValue", "isShortOptionGroup", "useDefaultValueOption", "objectGetOwn", "optionsGetOwn" }, .dependencies = &.{ "node:internal/primordials", "node:internal/errors" } } },
    .{ .name = "internal/util/throttle", .is_internal = true, .native = .{ .exports = &.{"default"}, .dependencies = &.{ "node:internal/errors", "node:events", "node:timers" } } },
    .{ .name = "internal/util/types", .is_internal = true, .native = .{ .exports = &.{ "default", "isArgumentsObject", "isArrayBuffer", "isAsyncFunction", "isBigIntObject", "isBooleanObject", "isDate", "isExternal", "isGeneratorFunction", "isGeneratorObject", "isMap", "isMapIterator", "isNativeError", "isModuleNamespaceObject", "isNumberObject", "isPromise", "isProxy", "isRegExp", "isSet", "isSetIterator", "isSharedArrayBuffer", "isStringObject", "isSymbolObject", "isWeakMap", "isWeakSet", "isAnyArrayBuffer", "isBoxedPrimitive", "isArrayBufferView", "isDataView", "isTypedArray", "isUint8Array", "isUint8ClampedArray", "isUint16Array", "isUint32Array", "isInt8Array", "isInt16Array", "isInt32Array", "isFloat16Array", "isFloat32Array", "isFloat64Array", "isBigInt64Array", "isBigUint64Array", "isKeyObject", "isCryptoKey" }, .dependencies = &.{} } },
    .{ .name = "internal/warnings", .is_internal = true, .native = .{ .exports = &.{ "emitWarning", "writeWarning" }, .dependencies = &.{} } },
    .{ .name = "module", .native = .{ .exports = &.{ "default", "Module", "builtinModules", "createRequire", "isBuiltin" }, .dependencies = &.{"node:internal/commonjs"} } },
    .{ .name = "path", .native = .{ .exports = &path_exports, .dependencies = &.{} } },
    .{ .name = "path/posix", .native = .{ .exports = &path_half_exports, .dependencies = &.{"node:path"} } },
    .{ .name = "path/win32", .native = .{ .exports = &path_half_exports, .dependencies = &.{"node:path"} } },
    .{ .name = "process", .native = .{ .exports = &process_exports, .dependencies = &.{"node:internal/globals/process"} } },
    .{ .name = "querystring", .native = .{ .exports = &.{ "default", "unescapeBuffer", "unescape", "escape", "stringify", "encode", "parse", "decode" }, .dependencies = &.{"node:buffer"} } },
    .{ .name = "string_decoder", .native = .{ .exports = &.{ "default", "StringDecoder" }, .dependencies = &.{ "node:buffer", "node:internal/buffer-binding", "node:internal/errors" } } },
    .{ .name = "timers", .native = .{ .exports = &.{ "default", "setTimeout", "clearTimeout", "setInterval", "clearInterval", "setImmediate", "clearImmediate", "promises" }, .dependencies = &.{"node:timers/promises"}, .global_modules = all_global_modules } },
    .{ .name = "timers/promises", .native = .{ .exports = &.{ "default", "setTimeout", "setImmediate", "setInterval", "scheduler" }, .dependencies = &.{"node:internal/errors"}, .global_modules = all_global_modules } },
    .{ .name = "util", .native = .{ .exports = &.{ "inspect", "format", "formatWithOptions", "stripVTControlCharacters", "styleText", "inherits", "callbackify", "promisify", "deprecate", "debuglog", "debug", "isDeepStrictEqual", "isPartialDeepStrictEqual", "markPromiseAsHandled", "aborted", "transferableAbortSignal", "transferableAbortController", "types", "debounce", "throttle", "MIMEType", "MIMEParams", "parseArgs", "diff", "TextEncoder", "TextDecoder", "default" }, .dependencies = &.{ "node:internal/errors", "node:internal/warnings", "node:util/types", "node:internal/util/comparisons", "node:internal/util/debounce", "node:internal/util/throttle", "node:internal/mime", "node:internal/util/parse_args/parse_args", "node:internal/util/diff", "node:timers" }, .global_modules = all_global_modules } },
    .{ .name = "util/types", .native = .{ .exports = &util_types_exports, .dependencies = &.{"node:internal/util/types"} } },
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
    .{ .name = "internal/globals/buffer", .globals = &.{"Buffer"} },
    .{ .name = "internal/globals/clone", .globals = &.{"structuredClone"} },
    .{ .name = "internal/globals/dom-exception", .globals = &.{"DOMException"} },
    .{ .name = "internal/globals/encoding", .globals = &.{ "TextEncoder", "TextDecoder", "atob", "btoa" } },
    .{ .name = "internal/globals/event-target", .globals = &.{ "Event", "EventTarget", "CustomEvent" } },
    .{ .name = "internal/globals/process", .globals = &.{"process"} },
};

//
// A mask with the bit of every module in global_modules.
//
pub const all_global_modules: u64 = (1 << global_modules.len) - 1;

//
// Returns the mask of the modules a program needs when its code names the global `name`: the
// bit of the module that defines it, every bit for globalThis and global, or 0 for a name none
// defines.
//
pub fn global_module_mask(name: []const u8) u64 {
    if (std.mem.eql(u8, name, "globalThis") or std.mem.eql(u8, name, "global")) {
        return all_global_modules;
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
    return modules[index].native;
}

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
