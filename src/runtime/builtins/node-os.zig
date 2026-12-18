//
// Implements node:os in Zig: node's operating system facts and queries, such as the
// processor, the platform, the host name, memory, processors, network interfaces, the
// current user and process priorities, following lib/os.js from v26.15.0. The facts
// come from the platform layer in src/runtime/platform.zig, which is the runtime's
// only access to the operating system. The module's dependencies are
// node:internal/errors, for the integer validator the priority functions throw
// through, and node:buffer, for the Buffer values userInfo gives and the encoding
// conversions it makes. node-modules.zig evaluates the module by calling evaluate_os
// here. docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const builtin = @import("builtin");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_native = @import("node-native.zig");
const node_process = @import("node-process.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The names node:os exports besides the default export, in the order the default
// export object holds them, which is the order evaluate_os fills their cells in.
//
pub const export_names = [_][]const u8{
    "arch",       "availableParallelism", "cpus",        "endianness",
    "freemem",    "getPriority",          "homedir",     "hostname",
    "loadavg",    "networkInterfaces",    "platform",    "release",
    "setPriority", "tmpdir",              "totalmem",    "type",
    "userInfo",   "uptime",               "version",     "machine",
    "constants",  "EOL",                  "devNull",
};

//
// The form a function of the module takes in node: a plain function, which a program
// can call with new and which holds a prototype object; a native function, which it
// cannot and which holds none; or a wrapped plain function, named wrappedFn and
// holding the plain function it wraps as withoutStackTrace, as node's homedir,
// hostname and uptime are.
//
pub const FunctionForm = enum {
    plain,
    native,
    wrapped,
};

//
// One constant of os.constants: its name and its value on each operating system jsn
// runs on, or null on a system that does not define it, as node's constants leave a
// name out where the system has no value for it.
//
pub const OsConstant = struct {
    //
    // The constant's name, such as EACCES or SIGINT.
    //
    name: []const u8,

    //
    // The constant's value on Linux, or null when Linux does not define it.
    //
    linux: ?i32,

    //
    // The constant's value on macOS, or null when macOS does not define it.
    //
    macos: ?i32,

    //
    // The constant's value on Windows, or null when Windows does not define it.
    //
    windows: ?i32,
};

//
// The error constants of os.constants.errno, in node's order: the POSIX error names
// with each system's values, then the Windows socket error names, which only Windows
// defines. The Linux values are node v26's on Linux; the macOS values are Darwin's
// errno values and the Windows values are the C runtime's, with the socket values
// from Winsock, as node gives them.
//
pub const errno_constants = [_]OsConstant{
    .{ .name = "E2BIG", .linux = 7, .macos = 7, .windows = 7 },
    .{ .name = "EACCES", .linux = 13, .macos = 13, .windows = 13 },
    .{ .name = "EADDRINUSE", .linux = 98, .macos = 48, .windows = 100 },
    .{ .name = "EADDRNOTAVAIL", .linux = 99, .macos = 49, .windows = 101 },
    .{ .name = "EAFNOSUPPORT", .linux = 97, .macos = 47, .windows = 102 },
    .{ .name = "EAGAIN", .linux = 11, .macos = 35, .windows = 11 },
    .{ .name = "EALREADY", .linux = 114, .macos = 37, .windows = 103 },
    .{ .name = "EBADF", .linux = 9, .macos = 9, .windows = 9 },
    .{ .name = "EBADMSG", .linux = 74, .macos = 94, .windows = 104 },
    .{ .name = "EBUSY", .linux = 16, .macos = 16, .windows = 16 },
    .{ .name = "ECANCELED", .linux = 125, .macos = 89, .windows = 105 },
    .{ .name = "ECHILD", .linux = 10, .macos = 10, .windows = 10 },
    .{ .name = "ECONNABORTED", .linux = 103, .macos = 53, .windows = 106 },
    .{ .name = "ECONNREFUSED", .linux = 111, .macos = 61, .windows = 107 },
    .{ .name = "ECONNRESET", .linux = 104, .macos = 54, .windows = 108 },
    .{ .name = "EDEADLK", .linux = 35, .macos = 11, .windows = 36 },
    .{ .name = "EDESTADDRREQ", .linux = 89, .macos = 39, .windows = 109 },
    .{ .name = "EDOM", .linux = 33, .macos = 33, .windows = 33 },
    .{ .name = "EDQUOT", .linux = 122, .macos = 69, .windows = null },
    .{ .name = "EEXIST", .linux = 17, .macos = 17, .windows = 17 },
    .{ .name = "EFAULT", .linux = 14, .macos = 14, .windows = 14 },
    .{ .name = "EFBIG", .linux = 27, .macos = 27, .windows = 27 },
    .{ .name = "EHOSTUNREACH", .linux = 113, .macos = 65, .windows = 110 },
    .{ .name = "EIDRM", .linux = 43, .macos = 90, .windows = 111 },
    .{ .name = "EILSEQ", .linux = 84, .macos = 92, .windows = 42 },
    .{ .name = "EINPROGRESS", .linux = 115, .macos = 36, .windows = 112 },
    .{ .name = "EINTR", .linux = 4, .macos = 4, .windows = 4 },
    .{ .name = "EINVAL", .linux = 22, .macos = 22, .windows = 22 },
    .{ .name = "EIO", .linux = 5, .macos = 5, .windows = 5 },
    .{ .name = "EISCONN", .linux = 106, .macos = 56, .windows = 113 },
    .{ .name = "EISDIR", .linux = 21, .macos = 21, .windows = 21 },
    .{ .name = "ELOOP", .linux = 40, .macos = 62, .windows = 114 },
    .{ .name = "EMFILE", .linux = 24, .macos = 24, .windows = 24 },
    .{ .name = "EMLINK", .linux = 31, .macos = 31, .windows = 31 },
    .{ .name = "EMSGSIZE", .linux = 90, .macos = 40, .windows = 115 },
    .{ .name = "EMULTIHOP", .linux = 72, .macos = 95, .windows = null },
    .{ .name = "ENAMETOOLONG", .linux = 36, .macos = 63, .windows = 38 },
    .{ .name = "ENETDOWN", .linux = 100, .macos = 50, .windows = 116 },
    .{ .name = "ENETRESET", .linux = 102, .macos = 52, .windows = 117 },
    .{ .name = "ENETUNREACH", .linux = 101, .macos = 51, .windows = 118 },
    .{ .name = "ENFILE", .linux = 23, .macos = 23, .windows = 23 },
    .{ .name = "ENOBUFS", .linux = 105, .macos = 55, .windows = 119 },
    .{ .name = "ENODATA", .linux = 61, .macos = 96, .windows = 120 },
    .{ .name = "ENODEV", .linux = 19, .macos = 19, .windows = 19 },
    .{ .name = "ENOENT", .linux = 2, .macos = 2, .windows = 2 },
    .{ .name = "ENOEXEC", .linux = 8, .macos = 8, .windows = 8 },
    .{ .name = "ENOLCK", .linux = 37, .macos = 77, .windows = 39 },
    .{ .name = "ENOLINK", .linux = 67, .macos = 97, .windows = 121 },
    .{ .name = "ENOMEM", .linux = 12, .macos = 12, .windows = 12 },
    .{ .name = "ENOMSG", .linux = 42, .macos = 91, .windows = 122 },
    .{ .name = "ENOPROTOOPT", .linux = 92, .macos = 42, .windows = 123 },
    .{ .name = "ENOSPC", .linux = 28, .macos = 28, .windows = 28 },
    .{ .name = "ENOSR", .linux = 63, .macos = 98, .windows = 124 },
    .{ .name = "ENOSTR", .linux = 60, .macos = 99, .windows = 125 },
    .{ .name = "ENOSYS", .linux = 38, .macos = 78, .windows = 40 },
    .{ .name = "ENOTCONN", .linux = 107, .macos = 57, .windows = 126 },
    .{ .name = "ENOTDIR", .linux = 20, .macos = 20, .windows = 20 },
    .{ .name = "ENOTEMPTY", .linux = 39, .macos = 66, .windows = 41 },
    .{ .name = "ENOTSOCK", .linux = 88, .macos = 38, .windows = 128 },
    .{ .name = "ENOTSUP", .linux = 95, .macos = 45, .windows = 129 },
    .{ .name = "ENOTTY", .linux = 25, .macos = 25, .windows = 25 },
    .{ .name = "ENXIO", .linux = 6, .macos = 6, .windows = 6 },
    .{ .name = "EOPNOTSUPP", .linux = 95, .macos = 102, .windows = 130 },
    .{ .name = "EOVERFLOW", .linux = 75, .macos = 84, .windows = 132 },
    .{ .name = "EPERM", .linux = 1, .macos = 1, .windows = 1 },
    .{ .name = "EPIPE", .linux = 32, .macos = 32, .windows = 32 },
    .{ .name = "EPROTO", .linux = 71, .macos = 100, .windows = 134 },
    .{ .name = "EPROTONOSUPPORT", .linux = 93, .macos = 43, .windows = 135 },
    .{ .name = "EPROTOTYPE", .linux = 91, .macos = 41, .windows = 136 },
    .{ .name = "ERANGE", .linux = 34, .macos = 34, .windows = 34 },
    .{ .name = "EROFS", .linux = 30, .macos = 30, .windows = 30 },
    .{ .name = "ESPIPE", .linux = 29, .macos = 29, .windows = 29 },
    .{ .name = "ESRCH", .linux = 3, .macos = 3, .windows = 3 },
    .{ .name = "ESTALE", .linux = 116, .macos = 70, .windows = null },
    .{ .name = "ETIME", .linux = 62, .macos = 101, .windows = 137 },
    .{ .name = "ETIMEDOUT", .linux = 110, .macos = 60, .windows = 138 },
    .{ .name = "ETXTBSY", .linux = 26, .macos = 26, .windows = 139 },
    .{ .name = "EWOULDBLOCK", .linux = 11, .macos = 35, .windows = 140 },
    .{ .name = "EXDEV", .linux = 18, .macos = 18, .windows = 18 },
    .{ .name = "WSAEINTR", .linux = null, .macos = null, .windows = 10004 },
    .{ .name = "WSAEBADF", .linux = null, .macos = null, .windows = 10009 },
    .{ .name = "WSAEACCES", .linux = null, .macos = null, .windows = 10013 },
    .{ .name = "WSAEFAULT", .linux = null, .macos = null, .windows = 10014 },
    .{ .name = "WSAEINVAL", .linux = null, .macos = null, .windows = 10022 },
    .{ .name = "WSAEMFILE", .linux = null, .macos = null, .windows = 10024 },
    .{ .name = "WSAEWOULDBLOCK", .linux = null, .macos = null, .windows = 10035 },
    .{ .name = "WSAEINPROGRESS", .linux = null, .macos = null, .windows = 10036 },
    .{ .name = "WSAEALREADY", .linux = null, .macos = null, .windows = 10037 },
    .{ .name = "WSAENOTSOCK", .linux = null, .macos = null, .windows = 10038 },
    .{ .name = "WSAEDESTADDRREQ", .linux = null, .macos = null, .windows = 10039 },
    .{ .name = "WSAEMSGSIZE", .linux = null, .macos = null, .windows = 10040 },
    .{ .name = "WSAEPROTOTYPE", .linux = null, .macos = null, .windows = 10041 },
    .{ .name = "WSAENOPROTOOPT", .linux = null, .macos = null, .windows = 10042 },
    .{ .name = "WSAEPROTONOSUPPORT", .linux = null, .macos = null, .windows = 10043 },
    .{ .name = "WSAESOCKTNOSUPPORT", .linux = null, .macos = null, .windows = 10044 },
    .{ .name = "WSAEOPNOTSUPP", .linux = null, .macos = null, .windows = 10045 },
    .{ .name = "WSAEPFNOSUPPORT", .linux = null, .macos = null, .windows = 10046 },
    .{ .name = "WSAEAFNOSUPPORT", .linux = null, .macos = null, .windows = 10047 },
    .{ .name = "WSAEADDRINUSE", .linux = null, .macos = null, .windows = 10048 },
    .{ .name = "WSAEADDRNOTAVAIL", .linux = null, .macos = null, .windows = 10049 },
    .{ .name = "WSAENETDOWN", .linux = null, .macos = null, .windows = 10050 },
    .{ .name = "WSAENETUNREACH", .linux = null, .macos = null, .windows = 10051 },
    .{ .name = "WSAENETRESET", .linux = null, .macos = null, .windows = 10052 },
    .{ .name = "WSAECONNABORTED", .linux = null, .macos = null, .windows = 10053 },
    .{ .name = "WSAECONNRESET", .linux = null, .macos = null, .windows = 10054 },
    .{ .name = "WSAENOBUFS", .linux = null, .macos = null, .windows = 10055 },
    .{ .name = "WSAEISCONN", .linux = null, .macos = null, .windows = 10056 },
    .{ .name = "WSAENOTCONN", .linux = null, .macos = null, .windows = 10057 },
    .{ .name = "WSAESHUTDOWN", .linux = null, .macos = null, .windows = 10058 },
    .{ .name = "WSAETOOMANYREFS", .linux = null, .macos = null, .windows = 10059 },
    .{ .name = "WSAETIMEDOUT", .linux = null, .macos = null, .windows = 10060 },
    .{ .name = "WSAECONNREFUSED", .linux = null, .macos = null, .windows = 10061 },
    .{ .name = "WSAELOOP", .linux = null, .macos = null, .windows = 10062 },
    .{ .name = "WSAENAMETOOLONG", .linux = null, .macos = null, .windows = 10063 },
    .{ .name = "WSAEHOSTDOWN", .linux = null, .macos = null, .windows = 10064 },
    .{ .name = "WSAEHOSTUNREACH", .linux = null, .macos = null, .windows = 10065 },
    .{ .name = "WSAENOTEMPTY", .linux = null, .macos = null, .windows = 10066 },
    .{ .name = "WSAEPROCLIM", .linux = null, .macos = null, .windows = 10067 },
    .{ .name = "WSAEUSERS", .linux = null, .macos = null, .windows = 10068 },
    .{ .name = "WSAEDQUOT", .linux = null, .macos = null, .windows = 10069 },
    .{ .name = "WSAESTALE", .linux = null, .macos = null, .windows = 10070 },
    .{ .name = "WSAEREMOTE", .linux = null, .macos = null, .windows = 10071 },
    .{ .name = "WSASYSNOTREADY", .linux = null, .macos = null, .windows = 10091 },
    .{ .name = "WSAVERNOTSUPPORTED", .linux = null, .macos = null, .windows = 10092 },
    .{ .name = "WSANOTINITIALISED", .linux = null, .macos = null, .windows = 10093 },
    .{ .name = "WSAEDISCON", .linux = null, .macos = null, .windows = 10101 },
    .{ .name = "WSAENOMORE", .linux = null, .macos = null, .windows = 10102 },
    .{ .name = "WSAECANCELLED", .linux = null, .macos = null, .windows = 10103 },
    .{ .name = "WSAEINVALIDPROCTABLE", .linux = null, .macos = null, .windows = 10104 },
    .{ .name = "WSAEINVALIDPROVIDER", .linux = null, .macos = null, .windows = 10105 },
    .{ .name = "WSAEPROVIDERFAILEDINIT", .linux = null, .macos = null, .windows = 10106 },
    .{ .name = "WSASYSCALLFAILURE", .linux = null, .macos = null, .windows = 10107 },
    .{ .name = "WSASERVICE_NOT_FOUND", .linux = null, .macos = null, .windows = 10108 },
    .{ .name = "WSATYPE_NOT_FOUND", .linux = null, .macos = null, .windows = 10109 },
    .{ .name = "WSA_E_NO_MORE", .linux = null, .macos = null, .windows = 10110 },
    .{ .name = "WSA_E_CANCELLED", .linux = null, .macos = null, .windows = 10111 },
    .{ .name = "WSAEREFUSED", .linux = null, .macos = null, .windows = 10112 },
};

//
// The signal constants of os.constants.signals, in node's order, with each system's
// signal numbers. A name a system does not define is left out on that system, such
// as SIGSTKFLT away from Linux and SIGBREAK away from Windows.
//
pub const signal_constants = [_]OsConstant{
    .{ .name = "SIGHUP", .linux = 1, .macos = 1, .windows = 1 },
    .{ .name = "SIGINT", .linux = 2, .macos = 2, .windows = 2 },
    .{ .name = "SIGQUIT", .linux = 3, .macos = 3, .windows = null },
    .{ .name = "SIGILL", .linux = 4, .macos = 4, .windows = 4 },
    .{ .name = "SIGTRAP", .linux = 5, .macos = 5, .windows = null },
    .{ .name = "SIGABRT", .linux = 6, .macos = 6, .windows = 22 },
    .{ .name = "SIGIOT", .linux = 6, .macos = 6, .windows = null },
    .{ .name = "SIGBUS", .linux = 7, .macos = 10, .windows = null },
    .{ .name = "SIGFPE", .linux = 8, .macos = 8, .windows = 8 },
    .{ .name = "SIGKILL", .linux = 9, .macos = 9, .windows = 9 },
    .{ .name = "SIGUSR1", .linux = 10, .macos = 30, .windows = null },
    .{ .name = "SIGSEGV", .linux = 11, .macos = 11, .windows = 11 },
    .{ .name = "SIGUSR2", .linux = 12, .macos = 31, .windows = null },
    .{ .name = "SIGPIPE", .linux = 13, .macos = 13, .windows = null },
    .{ .name = "SIGALRM", .linux = 14, .macos = 14, .windows = null },
    .{ .name = "SIGTERM", .linux = 15, .macos = 15, .windows = 15 },
    .{ .name = "SIGCHLD", .linux = 17, .macos = 20, .windows = null },
    .{ .name = "SIGSTKFLT", .linux = 16, .macos = null, .windows = null },
    .{ .name = "SIGCONT", .linux = 18, .macos = 19, .windows = null },
    .{ .name = "SIGSTOP", .linux = 19, .macos = 17, .windows = null },
    .{ .name = "SIGTSTP", .linux = 20, .macos = 18, .windows = null },
    .{ .name = "SIGBREAK", .linux = null, .macos = null, .windows = 21 },
    .{ .name = "SIGTTIN", .linux = 21, .macos = 21, .windows = null },
    .{ .name = "SIGTTOU", .linux = 22, .macos = 22, .windows = null },
    .{ .name = "SIGURG", .linux = 23, .macos = 16, .windows = null },
    .{ .name = "SIGXCPU", .linux = 24, .macos = 24, .windows = null },
    .{ .name = "SIGXFSZ", .linux = 25, .macos = 25, .windows = null },
    .{ .name = "SIGVTALRM", .linux = 26, .macos = 26, .windows = null },
    .{ .name = "SIGPROF", .linux = 27, .macos = 27, .windows = null },
    .{ .name = "SIGWINCH", .linux = 28, .macos = 28, .windows = 28 },
    .{ .name = "SIGIO", .linux = 29, .macos = 23, .windows = null },
    .{ .name = "SIGPOLL", .linux = 29, .macos = null, .windows = null },
    .{ .name = "SIGPWR", .linux = 30, .macos = null, .windows = null },
    .{ .name = "SIGINFO", .linux = null, .macos = 29, .windows = null },
    .{ .name = "SIGSYS", .linux = 31, .macos = 12, .windows = null },
};

//
// The dlopen constants of os.constants.dlopen, in node's order. Windows defines none
// of them, so its dlopen object is empty, and RTLD_DEEPBIND is Linux's alone.
//
pub const dlopen_constants = [_]OsConstant{
    .{ .name = "RTLD_LAZY", .linux = 1, .macos = 1, .windows = null },
    .{ .name = "RTLD_NOW", .linux = 2, .macos = 2, .windows = null },
    .{ .name = "RTLD_GLOBAL", .linux = 256, .macos = 8, .windows = null },
    .{ .name = "RTLD_LOCAL", .linux = 0, .macos = 4, .windows = null },
    .{ .name = "RTLD_DEEPBIND", .linux = 8, .macos = null, .windows = null },
};

//
// The priority constants of os.constants.priority, in node's order, the same values
// on every system.
//
pub const priority_constants = [_]OsConstant{
    .{ .name = "PRIORITY_LOW", .linux = 19, .macos = 19, .windows = 19 },
    .{ .name = "PRIORITY_BELOW_NORMAL", .linux = 10, .macos = 10, .windows = 10 },
    .{ .name = "PRIORITY_NORMAL", .linux = 0, .macos = 0, .windows = 0 },
    .{ .name = "PRIORITY_ABOVE_NORMAL", .linux = -7, .macos = -7, .windows = -7 },
    .{ .name = "PRIORITY_HIGH", .linux = -14, .macos = -14, .windows = -14 },
    .{ .name = "PRIORITY_HIGHEST", .linux = -20, .macos = -20, .windows = -20 },
};

//
// One error name and the message node gives it in a system error, from libuv's
// message table, which node puts after the name in the message and in the error's
// info object.
//
pub const ErrorMessage = struct {
    //
    // The error name, such as ESRCH.
    //
    name: []const u8,

    //
    // The message for the name, such as "no such process".
    //
    message: []const u8,
};

//
// The messages for the error names a system error can carry, in the order of
// errno_constants without the Windows socket names.
//
pub const error_messages = [_]ErrorMessage{
    .{ .name = "E2BIG", .message = "argument list too long" },
    .{ .name = "EACCES", .message = "permission denied" },
    .{ .name = "EADDRINUSE", .message = "address already in use" },
    .{ .name = "EADDRNOTAVAIL", .message = "address not available" },
    .{ .name = "EAFNOSUPPORT", .message = "address family not supported" },
    .{ .name = "EAGAIN", .message = "resource temporarily unavailable" },
    .{ .name = "EALREADY", .message = "connection already in progress" },
    .{ .name = "EBADF", .message = "bad file descriptor" },
    .{ .name = "EBADMSG", .message = "bad message" },
    .{ .name = "EBUSY", .message = "resource busy or locked" },
    .{ .name = "ECANCELED", .message = "operation canceled" },
    .{ .name = "ECHILD", .message = "no child processes" },
    .{ .name = "ECONNABORTED", .message = "software caused connection abort" },
    .{ .name = "ECONNREFUSED", .message = "connection refused" },
    .{ .name = "ECONNRESET", .message = "connection reset by peer" },
    .{ .name = "EDEADLK", .message = "resource deadlock would occur" },
    .{ .name = "EDESTADDRREQ", .message = "destination address required" },
    .{ .name = "EDOM", .message = "numerical argument out of domain" },
    .{ .name = "EDQUOT", .message = "disk quota exceeded" },
    .{ .name = "EEXIST", .message = "file already exists" },
    .{ .name = "EFAULT", .message = "bad address in system call argument" },
    .{ .name = "EFBIG", .message = "file too large" },
    .{ .name = "EHOSTUNREACH", .message = "host is unreachable" },
    .{ .name = "EIDRM", .message = "identifier removed" },
    .{ .name = "EILSEQ", .message = "illegal byte sequence" },
    .{ .name = "EINPROGRESS", .message = "operation now in progress" },
    .{ .name = "EINTR", .message = "interrupted system call" },
    .{ .name = "EINVAL", .message = "invalid argument" },
    .{ .name = "EIO", .message = "i/o error" },
    .{ .name = "EISCONN", .message = "socket is already connected" },
    .{ .name = "EISDIR", .message = "illegal operation on a directory" },
    .{ .name = "ELOOP", .message = "too many symbolic links encountered" },
    .{ .name = "EMFILE", .message = "too many open files" },
    .{ .name = "EMLINK", .message = "too many links" },
    .{ .name = "EMSGSIZE", .message = "message too long" },
    .{ .name = "EMULTIHOP", .message = "multihop attempted" },
    .{ .name = "ENAMETOOLONG", .message = "name too long" },
    .{ .name = "ENETDOWN", .message = "network is down" },
    .{ .name = "ENETRESET", .message = "network dropped connection on reset" },
    .{ .name = "ENETUNREACH", .message = "network is unreachable" },
    .{ .name = "ENFILE", .message = "file table overflow" },
    .{ .name = "ENOBUFS", .message = "no buffer space available" },
    .{ .name = "ENODATA", .message = "no data available" },
    .{ .name = "ENODEV", .message = "no such device" },
    .{ .name = "ENOENT", .message = "no such file or directory" },
    .{ .name = "ENOEXEC", .message = "exec format error" },
    .{ .name = "ENOLCK", .message = "no locks available" },
    .{ .name = "ENOLINK", .message = "link has been severed" },
    .{ .name = "ENOMEM", .message = "not enough memory" },
    .{ .name = "ENOMSG", .message = "no message of desired type" },
    .{ .name = "ENOPROTOOPT", .message = "protocol not available" },
    .{ .name = "ENOSPC", .message = "no space left on device" },
    .{ .name = "ENOSR", .message = "out of streams resources" },
    .{ .name = "ENOSTR", .message = "device not a stream" },
    .{ .name = "ENOSYS", .message = "function not implemented" },
    .{ .name = "ENOTCONN", .message = "socket is not connected" },
    .{ .name = "ENOTDIR", .message = "not a directory" },
    .{ .name = "ENOTEMPTY", .message = "directory not empty" },
    .{ .name = "ENOTSOCK", .message = "socket operation on non-socket" },
    .{ .name = "ENOTSUP", .message = "operation not supported on socket" },
    .{ .name = "ENOTTY", .message = "inappropriate ioctl for device" },
    .{ .name = "ENXIO", .message = "no such device or address" },
    .{ .name = "EOPNOTSUPP", .message = "operation not supported on socket" },
    .{ .name = "EOVERFLOW", .message = "value too large for defined data type" },
    .{ .name = "EPERM", .message = "operation not permitted" },
    .{ .name = "EPIPE", .message = "broken pipe" },
    .{ .name = "EPROTO", .message = "protocol error" },
    .{ .name = "EPROTONOSUPPORT", .message = "protocol not supported" },
    .{ .name = "EPROTOTYPE", .message = "protocol wrong type for socket" },
    .{ .name = "ERANGE", .message = "result too large" },
    .{ .name = "EROFS", .message = "read-only file system" },
    .{ .name = "ESPIPE", .message = "invalid seek" },
    .{ .name = "ESRCH", .message = "no such process" },
    .{ .name = "ESTALE", .message = "stale file handle" },
    .{ .name = "ETIME", .message = "timer expired" },
    .{ .name = "ETIMEDOUT", .message = "connection timed out" },
    .{ .name = "ETXTBSY", .message = "text file is busy" },
    .{ .name = "EWOULDBLOCK", .message = "resource temporarily unavailable" },
    .{ .name = "EXDEV", .message = "cross-device link not permitted" },
};

//
// One error name and the negative code libuv gives it on Windows, where node's
// system errors carry that code as their errno instead of a system value. Only the
// names libuv maps are here; a name it does not map keeps the with its sign reversed system value.
//
pub const LibuvErrorCode = struct {
    //
    // The error name, such as ESRCH.
    //
    name: []const u8,

    //
    // The negative code libuv gives the name on Windows.
    //
    code: i32,
};

//
// The libuv error codes on Windows, for turning a system value into the errno node
// reports there and for naming a code the platform layer gives in that form.
//
pub const libuv_error_codes = [_]LibuvErrorCode{
    .{ .name = "E2BIG", .code = -4093 },
    .{ .name = "EACCES", .code = -4092 },
    .{ .name = "EADDRINUSE", .code = -4091 },
    .{ .name = "EADDRNOTAVAIL", .code = -4090 },
    .{ .name = "EAFNOSUPPORT", .code = -4089 },
    .{ .name = "EAGAIN", .code = -4088 },
    .{ .name = "EALREADY", .code = -4087 },
    .{ .name = "EBADF", .code = -4086 },
    .{ .name = "EBUSY", .code = -4085 },
    .{ .name = "ECANCELED", .code = -4084 },
    .{ .name = "ECONNABORTED", .code = -4079 },
    .{ .name = "ECONNREFUSED", .code = -4078 },
    .{ .name = "ECONNRESET", .code = -4077 },
    .{ .name = "EDESTADDRREQ", .code = -4076 },
    .{ .name = "EEXIST", .code = -4075 },
    .{ .name = "EFBIG", .code = -4074 },
    .{ .name = "EHOSTUNREACH", .code = -4073 },
    .{ .name = "EINTR", .code = -4072 },
    .{ .name = "EINVAL", .code = -4071 },
    .{ .name = "EIO", .code = -4070 },
    .{ .name = "EISCONN", .code = -4069 },
    .{ .name = "EISDIR", .code = -4068 },
    .{ .name = "ELOOP", .code = -4067 },
    .{ .name = "EMFILE", .code = -4066 },
    .{ .name = "EMSGSIZE", .code = -4065 },
    .{ .name = "ENAMETOOLONG", .code = -4064 },
    .{ .name = "ENETDOWN", .code = -4063 },
    .{ .name = "ENETUNREACH", .code = -4062 },
    .{ .name = "ENFILE", .code = -4061 },
    .{ .name = "ENOBUFS", .code = -4060 },
    .{ .name = "ENODEV", .code = -4059 },
    .{ .name = "ENOENT", .code = -4058 },
    .{ .name = "ENOMEM", .code = -4057 },
    .{ .name = "ENOSPC", .code = -4055 },
    .{ .name = "ENOSYS", .code = -4054 },
    .{ .name = "ENOTCONN", .code = -4053 },
    .{ .name = "ENOTDIR", .code = -4052 },
    .{ .name = "ENOTEMPTY", .code = -4051 },
    .{ .name = "ENOTSOCK", .code = -4050 },
    .{ .name = "ENOTSUP", .code = -4049 },
    .{ .name = "EPERM", .code = -4048 },
    .{ .name = "EPIPE", .code = -4047 },
    .{ .name = "EPROTO", .code = -4046 },
    .{ .name = "EPROTONOSUPPORT", .code = -4045 },
    .{ .name = "EPROTOTYPE", .code = -4044 },
    .{ .name = "ERANGE", .code = -4043 },
    .{ .name = "EROFS", .code = -4042 },
    .{ .name = "ESPIPE", .code = -4040 },
    .{ .name = "ESRCH", .code = -4039 },
    .{ .name = "ETIMEDOUT", .code = -4038 },
    .{ .name = "ETXTBSY", .code = -4037 },
    .{ .name = "EXDEV", .code = -4036 },
    .{ .name = "ENXIO", .code = -4035 },
    .{ .name = "EMLINK", .code = -4034 },
};

//
// Fills node:os's exports: the operating system object as the default export and each
// of its properties as a named export with the same value. The module's dependencies,
// in the order its description in the module table lists them, are
// node:internal/errors first and node:buffer second.
//
pub fn evaluate_os(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const validate_integer = try node_modules.dependency_export(
        rt,
        index,
        0,
        "validateInteger",
    );
    assert(object.is_callable(validate_integer));
    node_shared.state_set(rt, state, "validateInteger", validate_integer);
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    assert(value_module.is_object(buffer));
    node_shared.state_set(rt, state, "Buffer", buffer);
    const made = create_os_object(rt, state);
    assert(value_module.is_object(made));
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes the object node:os gives as its default export: an ordinary object
// holding the functions, the constants and the two strings in node's order, each
// function holding the shared state in its first slot. The functions node marks with
// Symbol.toPrimitive carry one that gives the same value as calling the function.
//
pub fn create_os_object(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    _ = define_os_function(rt, made, state, "arch", arch_body, "arch", 0, .plain, true);
    _ = define_os_function(
        rt,
        made,
        state,
        "availableParallelism",
        available_parallelism_body,
        "",
        0,
        .native,
        true,
    );
    _ = define_os_function(rt, made, state, "cpus", cpus_body, "cpus", 0, .plain, false);
    _ = define_os_function(
        rt,
        made,
        state,
        "endianness",
        endianness_body,
        "endianness",
        0,
        .plain,
        true,
    );
    _ = define_os_function(rt, made, state, "freemem", freemem_body, "", 0, .native, true);
    _ = define_os_function(
        rt,
        made,
        state,
        "getPriority",
        get_priority_body,
        "getPriority",
        1,
        .plain,
        false,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "homedir",
        homedir_body,
        "wrappedFn",
        0,
        .wrapped,
        true,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "hostname",
        hostname_body,
        "wrappedFn",
        0,
        .wrapped,
        true,
    );
    _ = define_os_function(rt, made, state, "loadavg", loadavg_body, "loadavg", 0, .plain, false);
    _ = define_os_function(
        rt,
        made,
        state,
        "networkInterfaces",
        network_interfaces_body,
        "networkInterfaces",
        0,
        .plain,
        false,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "platform",
        platform_body,
        "platform",
        0,
        .plain,
        true,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "release",
        release_body,
        "getOSRelease",
        0,
        .native,
        true,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "setPriority",
        set_priority_body,
        "setPriority",
        2,
        .plain,
        false,
    );
    _ = define_os_function(rt, made, state, "tmpdir", tmpdir_body, "tmpdir", 0, .plain, true);
    _ = define_os_function(
        rt,
        made,
        state,
        "totalmem",
        totalmem_body,
        "",
        0,
        .native,
        true,
    );
    _ = define_os_function(rt, made, state, "type", type_body, "getOSType", 0, .native, true);
    _ = define_os_function(
        rt,
        made,
        state,
        "userInfo",
        user_info_body,
        "userInfo",
        1,
        .plain,
        false,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "uptime",
        uptime_body,
        "wrappedFn",
        0,
        .wrapped,
        true,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "version",
        version_body,
        "getOSVersion",
        0,
        .native,
        true,
    );
    _ = define_os_function(
        rt,
        made,
        state,
        "machine",
        machine_body,
        "getMachine",
        0,
        .native,
        true,
    );
    const constants = make_constants(rt, rt.platform.os);
    node_shared.define_data(rt, made, "constants", constants, attribute.enumerable);
    const end_of_line = node_shared.text_value(rt, end_of_line_text(rt.platform.os));
    const string_attributes = attribute.enumerable | attribute.configurable;
    node_shared.define_data(rt, made, "EOL", end_of_line, string_attributes);
    const dev_null = node_shared.text_value(rt, dev_null_path(rt.platform.os));
    node_shared.define_data(rt, made, "devNull", dev_null, string_attributes);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines one function of the module on `target` under `name`, writable, enumerable
// and configurable as node's object holds them, in the form node gives it and with a
// Symbol.toPrimitive when node marks it with one. Returns the function.
//
pub fn define_os_function(
    rt: *Runtime,
    target: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
    form: FunctionForm,
    has_to_primitive: bool,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    var made = undefined_value;
    switch (form) {
        .plain => {
            made = node_shared.make_plain_function(rt, body, function_name, length, state);
        },
        .native => {
            const name_value = node_shared.text_value(rt, function_name);
            made = define.create_function(rt, body, name_value, length);
            define.slots_of(made)[0] = state;
        },
        .wrapped => {
            made = make_wrapped_function(rt, state, body);
        },
    }
    assert(object.is_callable(made));
    if (has_to_primitive) {
        add_to_primitive(rt, state, made);
    }
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Makes a wrapped function as node's homedir, hostname and uptime are: a plain
// function named wrappedFn holding the same body in a plain function named checkError
// as its withoutStackTrace property, writable, enumerable and configurable. Calling
// either runs the body.
//
pub fn make_wrapped_function(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
) Value {
    assert(value_module.is_object(state));
    const inner = node_shared.make_plain_function(rt, body, "checkError", 0, state);
    const made = node_shared.make_plain_function(rt, body, "wrappedFn", 0, state);
    assert(object.is_callable(inner));
    assert(object.is_callable(made));
    node_shared.define_data(rt, made, "withoutStackTrace", inner, attribute.default_data);
    return made;
}

//
// Defines Symbol.toPrimitive on `target`, writable, enumerable and configurable as
// node defines it, holding an anonymous native function that calls `target` and
// gives what it gives, whatever hint or this value it is called with.
//
pub fn add_to_primitive(rt: *Runtime, state: Value, target: Value) void {
    assert(value_module.is_object(state));
    assert(object.is_callable(target));
    const name_value = node_shared.text_value(rt, "");
    const made = define.create_function(rt, to_primitive_body, name_value, 0);
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = target;
    const key = runtime_state.well_known_symbol(rt, .to_primitive);
    object.define_property_with_attributes(rt, target, key, made, attribute.default_data);
    assert(define.slots_of(made)[1] == target);
}

//
// Symbol.toPrimitive(): calls the function it was defined on, which the second slot
// holds, with no arguments and gives what the call gives, as node's does for the
// functions it marks.
//
pub fn to_primitive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = define.slots_of(call.callee)[1];
    assert(object.is_callable(target));
    const result = try function.call(rt, target, undefined_value, &.{});
    assert(result != value_module.empty_value);
    return result;
}

//
// Makes the os.constants object for a system: a null-prototype object holding
// UV_UDP_REUSEADDR and the dlopen, errno, signals and priority groups in node's
// order. The number and the values inside the groups are enumerable and neither
// writable nor configurable; the groups themselves are writable, enumerable and
// configurable, and no part of the object is frozen.
//
pub fn make_constants(rt: *Runtime, os: platform_module.Os) Value {
    const made = object.create_object(rt, null_value);
    assert(value_module.is_object(made));
    define_constant_value(rt, made, "UV_UDP_REUSEADDR", 4);
    const dlopen = make_constant_group(rt, os, &dlopen_constants);
    node_shared.define_data(rt, made, "dlopen", dlopen, attribute.default_data);
    const errno_group = make_constant_group(rt, os, &errno_constants);
    node_shared.define_data(rt, made, "errno", errno_group, attribute.default_data);
    const signals = make_constant_group(rt, os, &signal_constants);
    node_shared.define_data(rt, made, "signals", signals, attribute.default_data);
    const priority = make_constant_group(rt, os, &priority_constants);
    node_shared.define_data(rt, made, "priority", priority, attribute.default_data);
    assert(object.get_prototype_of(rt, made) catch unreachable == null_value);
    return made;
}

//
// Makes one group of os.constants for a system: a null-prototype object holding each
// constant of the table the system defines, in the table's order, enumerable and
// neither writable nor configurable.
//
pub fn make_constant_group(
    rt: *Runtime,
    os: platform_module.Os,
    table: []const OsConstant,
) Value {
    assert(table.len > 0);
    const made = object.create_object(rt, null_value);
    assert(value_module.is_object(made));
    for (table) |entry| {
        const value = constant_value(entry, os);
        if (value) |held| {
            define_constant_value(rt, made, entry.name, held);
        }
    }
    assert(object.get_prototype_of(rt, made) catch unreachable == null_value);
    return made;
}

//
// Defines one constant value on `target`, enumerable and neither writable nor
// configurable, as node's constants hold their values.
//
pub fn define_constant_value(rt: *Runtime, target: Value, name: []const u8, value: i32) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const number = value_module.from_number(@floatFromInt(value));
    node_shared.define_data(rt, target, name, number, attribute.enumerable);
    assert(value_module.is_number(number));
}

//
// Returns a constant's value on a system, or null when the system does not define
// it.
//
pub fn constant_value(entry: OsConstant, os: platform_module.Os) ?i32 {
    assert(entry.name.len > 0);
    switch (os) {
        .linux => {
            return entry.linux;
        },
        .macos => {
            return entry.macos;
        },
        .windows => {
            return entry.windows;
        },
    }
}

//
// Returns the end-of-line marker of a system, as os.EOL gives it.
//
pub fn end_of_line_text(os: platform_module.Os) []const u8 {
    switch (os) {
        .linux => {
            return "\n";
        },
        .macos => {
            return "\n";
        },
        .windows => {
            return "\r\n";
        },
    }
}

//
// Returns the path of a system's null device, as os.devNull gives it.
//
pub fn dev_null_path(os: platform_module.Os) []const u8 {
    switch (os) {
        .linux => {
            return "/dev/null";
        },
        .macos => {
            return "/dev/null";
        },
        .windows => {
            return "\\\\.\\nul";
        },
    }
}

//
// Returns a system's name as os.type gives it, the name uname gives the system.
//
pub fn os_type_name(os: platform_module.Os) []const u8 {
    switch (os) {
        .linux => {
            return "Linux";
        },
        .macos => {
            return "Darwin";
        },
        .windows => {
            return "Windows_NT";
        },
    }
}

//
// Returns the endianness name os.endianness gives for a byte order.
//
pub fn endianness_name(endian: std.builtin.Endian) []const u8 {
    switch (endian) {
        .little => {
            return "LE";
        },
        .big => {
            return "BE";
        },
    }
}

//
// arch(): node's name for the processor the program was compiled for, as
// process.arch gives it.
//
pub fn arch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const name = node_process.arch_name(builtin.cpu.arch);
    assert(name.len > 0);
    const result = node_shared.text_value(rt, name);
    return node_shared.finish_construct(made, result);
}

//
// availableParallelism(): the number of logical processors the program can use, as
// the platform layer counts them.
//
pub fn available_parallelism_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const count = platform_module.available_parallelism(&rt.platform);
    assert(count <= std.math.maxInt(i32));
    return value_module.from_number(@floatFromInt(count));
}

//
// cpus(): an array with one ordinary object for each logical processor,
// holding its model, its speed in megahertz and an ordinary times object with
// the milliseconds it has spent in each mode, in node's order.
//
pub fn cpus_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    var capacity: u32 = 256;
    var infos = gpa.alloc(platform_module.CpuInfo, capacity) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    var count = platform_module.cpu_infos(&rt.platform, infos);
    while (count >= capacity) {
        const next = next_capacity(capacity, count);
        if (next == capacity) {
            break;
        }
        gpa.free(infos);
        capacity = next;
        infos = gpa.alloc(platform_module.CpuInfo, capacity) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        count = platform_module.cpu_infos(&rt.platform, infos);
    }
    const held = @min(count, capacity);
    const result = array.create_array(rt, held);
    var index: u32 = 0;
    while (index < held) : (index += 1) {
        array.append(rt, result, make_cpu_object(rt, &infos[index]));
    }
    gpa.free(infos);
    assert(array.length_of(result) == held);
    return node_shared.finish_construct(made, result);
}

//
// Makes one entry of the cpus array from a processor the platform layer described.
//
pub fn make_cpu_object(rt: *Runtime, info: *const platform_module.CpuInfo) Value {
    assert(info.model_length <= info.model.len);
    const made = object.create_plain_object(rt);
    const model = fixed_text(&info.model, info.model_length);
    node_shared.define_data(rt, made, "model", text_from_bytes(rt, model), attribute.default_data);
    const speed = value_module.from_number(@floatFromInt(info.speed_mhz));
    node_shared.define_data(rt, made, "speed", speed, attribute.default_data);
    const times = object.create_plain_object(rt);
    define_milliseconds(rt, times, "user", info.times.user);
    define_milliseconds(rt, times, "nice", info.times.nice);
    define_milliseconds(rt, times, "sys", info.times.system);
    define_milliseconds(rt, times, "idle", info.times.idle);
    define_milliseconds(rt, times, "irq", info.times.interrupt);
    node_shared.define_data(rt, made, "times", times, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a count of milliseconds on `target` under `name`, writable, enumerable and
// configurable, for a processor's times.
//
pub fn define_milliseconds(rt: *Runtime, target: Value, name: []const u8, value: u64) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const number = value_module.from_number(@floatFromInt(value));
    node_shared.define_data(rt, target, name, number, attribute.default_data);
    assert(value_module.is_number(number));
}

//
// Returns the capacity to ask the platform layer with next when it filled `capacity`
// entries and reported `count`: room for the count it reported when that is more
// than the capacity, double the capacity when it filled it exactly, and the capacity
// itself when it has reached the limit the module asks with, so the caller stops.
//
pub fn next_capacity(capacity: u32, count: u32) u32 {
    assert(capacity > 0);
    assert(capacity <= 65536);
    if (capacity >= 65536) {
        return capacity;
    }
    if (count > capacity) {
        return @min(count, 65536);
    }
    return @min(capacity * 2, 65536);
}

//
// Returns the text a fixed buffer and its length hold, cut at the buffer's end when
// the length runs past it, so a platform layer value can never read past its buffer.
//
pub fn fixed_text(buffer: []const u8, length: u32) []const u8 {
    assert(buffer.len > 0);
    const held = @min(@as(u64, length), @as(u64, buffer.len));
    assert(held <= buffer.len);
    return buffer[0..@intCast(held)];
}

//
// Returns a string value for text the platform layer gave, read as UTF-8 with a
// replacement character for a byte that starts no valid sequence.
//
pub fn text_from_bytes(rt: *Runtime, bytes: []const u8) Value {
    const made = string.string_from_wtf8(rt, bytes);
    assert(value_module.is_string(made));
    return made;
}

//
// endianness(): the byte order of the processor the program was compiled for, "LE"
// for both processors jsn compiles for.
//
pub fn endianness_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const name = endianness_name(builtin.cpu.arch.endian());
    assert(name.len == 2);
    const result = node_shared.text_value(rt, name);
    return node_shared.finish_construct(made, result);
}

//
// freemem(): the free system memory in bytes.
//
pub fn freemem_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const bytes = platform_module.free_memory(&rt.platform);
    assert(bytes <= std.math.maxInt(i64));
    return value_module.from_number(@floatFromInt(bytes));
}

//
// getPriority(pid): the scheduling priority of the process with the given id, or of
// this process when the id is left out or 0. The id is validated as node validates
// it, and a system failure throws node's system error for uv_os_getpriority.
//
pub fn get_priority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var pid_value = argument(call, 0);
    if (pid_value == undefined_value) {
        pid_value = value_module.from_number(0);
    }
    const pid = try validate_integer_argument(
        rt,
        state,
        pid_value,
        "pid",
        -2147483648,
        2147483647,
    );
    if (pid < 0) {
        const code = negative_pid_code(rt.platform.os);
        return throw_system_error(rt, "uv_os_getpriority", code);
    }
    const outcome = platform_module.priority_of(&rt.platform, pid);
    switch (outcome) {
        .value => |priority| {
            const result = value_module.from_number(@floatFromInt(priority));
            return node_shared.finish_construct(made, result);
        },
        .system_error => |code| {
            return throw_system_error(rt, "uv_os_getpriority", code);
        },
    }
}

//
// setPriority(pid, priority) and setPriority(priority): sets the scheduling priority
// of the process with the given id, or of this process when the id is left out, and
// gives undefined. Both arguments are validated as node validates them, the id
// first, and a system failure throws node's system error for uv_os_setpriority.
//
pub fn set_priority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var pid_value = argument(call, 0);
    var priority_value = argument(call, 1);
    if (priority_value == undefined_value) {
        priority_value = pid_value;
        pid_value = value_module.from_number(0);
    }
    const pid = try validate_integer_argument(
        rt,
        state,
        pid_value,
        "pid",
        -2147483648,
        2147483647,
    );
    const priority = try validate_integer_argument(
        rt,
        state,
        priority_value,
        "priority",
        -20,
        19,
    );
    assert(priority >= -20);
    assert(priority <= 19);
    if (pid < 0) {
        const code = negative_pid_code(rt.platform.os);
        return throw_system_error(rt, "uv_os_setpriority", code);
    }
    const outcome = platform_module.set_priority(&rt.platform, pid, @intCast(priority));
    if (outcome) |code| {
        return throw_system_error(rt, "uv_os_setpriority", code);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Validates `value` as an integer between `minimum` and `maximum` with
// node:internal/errors' validateInteger, which throws node's errors for a value of
// the wrong type or out of range, and returns it as an integer.
//
pub fn validate_integer_argument(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    minimum: i64,
    maximum: i64,
) Thrown!i64 {
    assert(name.len > 0);
    assert(minimum < maximum);
    const validate = try node_shared.state_get(rt, state, "validateInteger");
    assert(object.is_callable(validate));
    const arguments = [_]Value{
        value,
        node_shared.text_value(rt, name),
        value_module.from_number(@floatFromInt(minimum)),
        value_module.from_number(@floatFromInt(maximum)),
    };
    _ = try function.call(rt, validate, undefined_value, &arguments);
    assert(value_module.is_number(value));
    const number = value_module.to_number_unchecked(value);
    assert(number >= @as(f64, @floatFromInt(minimum)));
    assert(number <= @as(f64, @floatFromInt(maximum)));
    return @intFromFloat(number);
}

//
// homedir(): the current user's home directory, from the environment where node
// reads it there and otherwise from the user the platform layer describes. A failure
// to find one throws node's system error for uv_os_homedir.
//
pub fn homedir_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try home_directory_value(rt);
    assert(value_module.is_string(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns the home directory as a string value, reading the environment variables
// node reads on this system and falling back to the platform layer's user.
//
pub fn home_directory_value(rt: *Runtime) Thrown!Value {
    var home_buffer: [4096]u8 = undefined;
    var profile_buffer: [4096]u8 = undefined;
    var drive_buffer: [1024]u8 = undefined;
    var path_buffer: [4096]u8 = undefined;
    var user: platform_module.UserInfo = undefined;
    var user_home: ?[]const u8 = null;
    if (platform_module.user_info(&rt.platform, &user)) {
        user_home = fixed_text(&user.home_directory, user.home_directory_length);
    }
    const inputs: HomeDirectoryInputs = .{
        .home = environment_value(rt, "HOME", &home_buffer),
        .user_profile = environment_value(rt, "USERPROFILE", &profile_buffer),
        .home_drive = environment_value(rt, "HOMEDRIVE", &drive_buffer),
        .home_path = environment_value(rt, "HOMEPATH", &path_buffer),
        .user_home = user_home,
    };
    var out_buffer: [8192]u8 = undefined;
    const chosen = home_directory_from(rt.platform.os, &inputs, &out_buffer);
    if (chosen) |path| {
        return text_from_bytes(rt, path);
    }
    return throw_system_error(rt, "uv_os_homedir", 0);
}

//
// The values the home directory is chosen from: the environment variables node
// reads and the home directory of the user the platform layer describes, each null
// when it is not there. A variable that is set to an empty value is an empty slice,
// which the choice treats as node does on each system.
//
pub const HomeDirectoryInputs = struct {
    //
    // The HOME environment variable, read on Linux and macOS.
    //
    home: ?[]const u8,

    //
    // The USERPROFILE environment variable, read on Windows.
    //
    user_profile: ?[]const u8,

    //
    // The HOMEDRIVE environment variable, read on Windows.
    //
    home_drive: ?[]const u8,

    //
    // The HOMEPATH environment variable, read on Windows.
    //
    home_path: ?[]const u8,

    //
    // The home directory of the current user, or null when the platform layer could
    // not describe the user.
    //
    user_home: ?[]const u8,
};

//
// Chooses the home directory for a system from the values node reads, writing it
// into `buffer` and returning it, or returning null when no value gives one. On
// Linux and macOS HOME wins whenever it is set, even to an empty value, as node
// gives the empty string then. On Windows a non-empty USERPROFILE wins, then
// HOMEDRIVE and HOMEPATH together, then the user's home directory.
//
pub fn home_directory_from(
    os: platform_module.Os,
    inputs: *const HomeDirectoryInputs,
    buffer: []u8,
) ?[]u8 {
    assert(buffer.len > 0);
    switch (os) {
        .linux, .macos => {
            if (inputs.home) |home| {
                return copy_into_buffer(buffer, home);
            }
        },
        .windows => {
            if (inputs.user_profile) |profile| {
                if (profile.len > 0) {
                    return copy_into_buffer(buffer, profile);
                }
            }
            if (inputs.home_drive) |drive| {
                if (inputs.home_path) |path| {
                    if (drive.len > 0) {
                        if (path.len > 0) {
                            return join_into_buffer(buffer, drive, path);
                        }
                    }
                }
            }
        },
    }
    if (inputs.user_home) |user_home| {
        return copy_into_buffer(buffer, user_home);
    }
    return null;
}

//
// Copies `text` into `buffer` and returns the copy, or returns null when the text
// does not fit, so a value too long for the buffer is a failure the caller reports
// rather than a cut value.
//
pub fn copy_into_buffer(buffer: []u8, text: []const u8) ?[]u8 {
    assert(buffer.len > 0);
    if (text.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..text.len], text);
    assert(std.mem.eql(u8, buffer[0..text.len], text));
    return buffer[0..text.len];
}

//
// Copies `first` and `second` into `buffer` one after the other and returns the
// joined text, or returns null when the joined text does not fit.
//
pub fn join_into_buffer(buffer: []u8, first: []const u8, second: []const u8) ?[]u8 {
    assert(buffer.len > 0);
    assert(second.len > 0);
    if (first.len + second.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..first.len], first);
    @memcpy(buffer[first.len .. first.len + second.len], second);
    assert(buffer[first.len + second.len - 1] == second[second.len - 1]);
    return buffer[0 .. first.len + second.len];
}

//
// Returns the value of the environment variable `name` written into `buffer`, or
// null when the variable is not set or its value does not fit, as the platform layer
// gives it. A variable set to an empty value gives an empty slice.
//
pub fn environment_value(rt: *Runtime, name: []const u8, buffer: []u8) ?[]u8 {
    assert(name.len > 0);
    assert(buffer.len > 0);
    const value = platform_module.environment_variable(&rt.platform, name, buffer);
    if (value) |held| {
        assert(held.len <= buffer.len);
        return held;
    }
    return null;
}

//
// hostname(): the host name of the system. A failure to read it throws node's system
// error for uv_os_gethostname.
//
pub fn hostname_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    var buffer: [1024]u8 = undefined;
    const name = platform_module.host_name(&rt.platform, &buffer);
    if (name) |held| {
        const result = text_from_bytes(rt, held);
        return node_shared.finish_construct(made, result);
    }
    return throw_system_error(rt, "uv_os_gethostname", 0);
}

//
// loadavg(): the load averages over the last 1, 5 and 15 minutes as an array of
// three numbers, which are all zero on Windows.
//
pub fn loadavg_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const averages = platform_module.load_average(&rt.platform);
    const values = [_]Value{
        value_module.from_number(averages[0]),
        value_module.from_number(averages[1]),
        value_module.from_number(averages[2]),
    };
    const result = array.create_array_from(rt, &values);
    assert(array.length_of(result) == 3);
    return node_shared.finish_construct(made, result);
}

//
// networkInterfaces(): an ordinary object keyed by interface name, in the order
// the platform layer first gives each interface, holding an array of the addresses
// assigned to it. Each address is an ordinary object with its address, netmask,
// family, mac, internal and cidr, and its scopeid for an IPv6 address, in node's
// order.
//
pub fn network_interfaces_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    var capacity: u32 = 256;
    var addresses = gpa.alloc(platform_module.NetworkAddress, capacity) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    var count = platform_module.network_addresses(&rt.platform, addresses);
    while (count >= capacity) {
        const next = next_capacity(capacity, count);
        if (next == capacity) {
            break;
        }
        gpa.free(addresses);
        capacity = next;
        addresses = gpa.alloc(platform_module.NetworkAddress, capacity) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        count = platform_module.network_addresses(&rt.platform, addresses);
    }
    const held = @min(count, capacity);
    const result = object.create_plain_object(rt);
    var index: u32 = 0;
    while (index < held) : (index += 1) {
        try add_network_address(rt, result, &addresses[index]);
    }
    gpa.free(addresses);
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Adds one address the platform layer described to the networkInterfaces object,
// under its interface name, making the interface's array when this is its first
// address.
//
pub fn add_network_address(
    rt: *Runtime,
    result: Value,
    entry: *const platform_module.NetworkAddress,
) Thrown!void {
    assert(value_module.is_object(result));
    assert(entry.interface_name_length <= entry.interface_name.len);
    const name = fixed_text(&entry.interface_name, entry.interface_name_length);
    // The group is read as an own property, so an interface named for a
    // member of Object.prototype, such as toString, gets its own array
    // rather than the inherited member.
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, result, define.key_of(rt, name), &descriptor);
    var group = descriptor.value;
    if (!found) {
        group = array.create_array(rt, 0);
        node_shared.define_data(rt, result, name, group, attribute.default_data);
    }
    assert(value_module.is_object(group));
    array.append(rt, group, make_network_address_object(rt, entry));
}

//
// Makes one address object of networkInterfaces from an address the platform layer
// described, with the cidr worked out from the netmask, or null when the netmask is
// not a run of one bits followed by zero bits.
//
pub fn make_network_address_object(
    rt: *Runtime,
    entry: *const platform_module.NetworkAddress,
) Value {
    assert(entry.address_length <= entry.address.len);
    assert(entry.netmask_length <= entry.netmask.len);
    const made = object.create_plain_object(rt);
    const address = fixed_text(&entry.address, entry.address_length);
    const netmask = fixed_text(&entry.netmask, entry.netmask_length);
    node_shared.define_data(
        rt,
        made,
        "address",
        text_from_bytes(rt, address),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "netmask",
        text_from_bytes(rt, netmask),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "family",
        node_shared.text_value(rt, address_family_name(entry.family)),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "mac",
        text_from_bytes(rt, entry.mac[0..17]),
        attribute.default_data,
    );
    const internal = value_module.from_boolean(entry.internal);
    node_shared.define_data(rt, made, "internal", internal, attribute.default_data);
    var cidr_buffer: [128]u8 = undefined;
    const cidr = cidr_text(address, netmask, entry.family, &cidr_buffer);
    if (cidr) |held| {
        const cidr_value = text_from_bytes(rt, held);
        node_shared.define_data(rt, made, "cidr", cidr_value, attribute.default_data);
    } else {
        node_shared.define_data(rt, made, "cidr", null_value, attribute.default_data);
    }
    if (entry.family == .ipv6) {
        const scope = value_module.from_number(@floatFromInt(entry.scope_id));
        node_shared.define_data(rt, made, "scopeid", scope, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the family name node gives an address family, "IPv4" or "IPv6".
//
pub fn address_family_name(family: platform_module.AddressFamily) []const u8 {
    switch (family) {
        .ipv4 => {
            return "IPv4";
        },
        .ipv6 => {
            return "IPv6";
        },
    }
}

//
// Writes the cidr form of an address and netmask into `buffer`, the address, a slash
// and the count of one bits in the netmask, and returns it, or returns null when the
// netmask does not parse or its one bits are not a leading run.
//
pub fn cidr_text(
    address: []const u8,
    netmask: []const u8,
    family: platform_module.AddressFamily,
    buffer: []u8,
) ?[]u8 {
    assert(address.len > 0);
    assert(buffer.len > address.len);
    const prefix = netmask_prefix_length(netmask, family);
    if (prefix) |held| {
        const written = std.fmt.bufPrint(buffer, "{s}/{d}", .{ address, held }) catch {
            return null;
        };
        assert(written.len > address.len);
        return written;
    }
    return null;
}

//
// Returns the count of leading one bits in a netmask, or null when the netmask does
// not parse as an address of its family or a zero bit comes before a one bit.
//
pub fn netmask_prefix_length(
    netmask: []const u8,
    family: platform_module.AddressFamily,
) ?u32 {
    assert(netmask.len > 0);
    var bits: u128 = 0;
    var width: u32 = 0;
    switch (family) {
        .ipv4 => {
            const parsed = parse_ipv4_address(netmask);
            if (parsed) |held| {
                bits = held;
                width = 32;
            } else {
                return null;
            }
        },
        .ipv6 => {
            const parsed = parse_ipv6_address(netmask);
            if (parsed) |held| {
                bits = held;
                width = 128;
            } else {
                return null;
            }
        },
    }
    assert(width == 32 or width == 128);
    return leading_one_bits(bits, width);
}

//
// Returns the count of leading one bits in the top `width` bits of `bits`, or null
// when a one bit follows a zero bit within those bits.
//
pub fn leading_one_bits(bits: u128, width: u32) ?u32 {
    assert(width > 0);
    assert(width <= 128);
    var count: u32 = 0;
    var seen_zero = false;
    var position: u32 = 0;
    while (position < width) : (position += 1) {
        const shift: u7 = @intCast(127 - position);
        const bit = (bits >> shift) & 1;
        if (bit == 1) {
            if (seen_zero) {
                return null;
            }
            count += 1;
        } else {
            seen_zero = true;
        }
    }
    assert(count <= width);
    return count;
}

//
// Parses an IPv4 address in dotted decimal form into its bits in the top 32 bits of
// the result, or returns null when the text is not four decimal parts between 0 and
// 255 separated by dots.
//
pub fn parse_ipv4_address(text: []const u8) ?u128 {
    assert(text.len > 0);
    var result: u128 = 0;
    var parts: u32 = 0;
    var start: usize = 0;
    var position: usize = 0;
    while (position <= text.len) : (position += 1) {
        var at_end = position == text.len;
        if (!at_end) {
            at_end = text[position] == '.';
        }
        if (at_end) {
            const part = parse_decimal_part(text[start..position]);
            if (part) |held| {
                if (held > 255) {
                    return null;
                }
                result = (result << 8) | held;
                parts += 1;
                start = position + 1;
            } else {
                return null;
            }
        }
    }
    if (parts != 4) {
        return null;
    }
    assert(parts == 4);
    return result << 96;
}

//
// Parses a part of an address as a decimal number, or returns null when the part is
// empty, holds a character that is not a digit, or is longer than ten digits.
//
pub fn parse_decimal_part(text: []const u8) ?u32 {
    if (text.len == 0) {
        return null;
    }
    if (text.len > 10) {
        return null;
    }
    var result: u64 = 0;
    for (text) |character| {
        if (character < '0' or character > '9') {
            return null;
        }
        result = result * 10 + (character - '0');
    }
    assert(result <= 9999999999);
    if (result > std.math.maxInt(u32)) {
        return null;
    }
    return @intCast(result);
}

//
// Parses an IPv6 address into its 128 bits, or returns null when the text is not
// hexadecimal groups separated by colons with at most one run of two colons standing
// for the zero groups it leaves out. A dotted decimal tail counts as two groups.
//
pub fn parse_ipv6_address(text: []const u8) ?u128 {
    assert(text.len > 0);
    var groups: [8]u16 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
    var count: u32 = 0;
    var gap_at: ?u32 = null;
    var position: usize = 0;
    if (std.mem.startsWith(u8, text, "::")) {
        gap_at = 0;
        position = 2;
        if (position == text.len) {
            return 0;
        }
    } else {
        if (text[0] == ':') {
            return null;
        }
    }
    while (position < text.len) {
        var end = position;
        while (end < text.len and text[end] != ':') : (end += 1) {}
        const part = text[position..end];
        if (part.len == 0) {
            return null;
        }
        if (std.mem.indexOfScalar(u8, part, '.') != null) {
            const tail = parse_ipv4_address(part);
            if (tail) |held| {
                if (count > 6) {
                    return null;
                }
                groups[count] = @intCast((held >> 112) & 0xffff);
                groups[count + 1] = @intCast((held >> 96) & 0xffff);
                count += 2;
            } else {
                return null;
            }
            position = end;
            break;
        }
        const group = parse_hexadecimal_group(part);
        if (group) |held| {
            if (count >= 8) {
                return null;
            }
            groups[count] = held;
            count += 1;
        } else {
            return null;
        }
        position = end;
        if (position < text.len) {
            assert(text[position] == ':');
            if (position + 1 < text.len and text[position + 1] == ':') {
                if (gap_at != null) {
                    return null;
                }
                gap_at = count;
                position += 2;
                if (position == text.len) {
                    break;
                }
            } else {
                position += 1;
                if (position == text.len) {
                    return null;
                }
            }
        }
    }
    if (position != text.len) {
        return null;
    }
    return assemble_ipv6_groups(&groups, count, gap_at);
}

//
// Parses a group of an IPv6 address as a hexadecimal number of at most four digits,
// or returns null when the group is empty, longer, or holds another character.
//
pub fn parse_hexadecimal_group(text: []const u8) ?u16 {
    if (text.len == 0) {
        return null;
    }
    if (text.len > 4) {
        return null;
    }
    var result: u32 = 0;
    for (text) |character| {
        const digit = hexadecimal_digit(character);
        if (digit) |held| {
            result = result * 16 + held;
        } else {
            return null;
        }
    }
    assert(result <= 0xffff);
    return @intCast(result);
}

//
// Returns the value of a hexadecimal digit, or null when the character is not one.
//
pub fn hexadecimal_digit(character: u8) ?u32 {
    if (character >= '0' and character <= '9') {
        return character - '0';
    }
    if (character >= 'a' and character <= 'f') {
        return character - 'a' + 10;
    }
    if (character >= 'A' and character <= 'F') {
        return character - 'A' + 10;
    }
    return null;
}

//
// Assembles the groups an IPv6 address gave into its 128 bits, filling the gap a
// double colon left with zero groups, or returns null when the groups and the gap do
// not make eight groups.
//
pub fn assemble_ipv6_groups(groups: *const [8]u16, count: u32, gap_at: ?u32) ?u128 {
    assert(count <= 8);
    var result: u128 = 0;
    if (gap_at) |gap| {
        if (count >= 8) {
            return null;
        }
        assert(gap <= count);
        const zeros = 8 - count;
        var index: u32 = 0;
        while (index < 8) : (index += 1) {
            var group: u16 = 0;
            if (index < gap) {
                group = groups[index];
            } else {
                if (index >= gap + zeros) {
                    group = groups[index - zeros];
                }
            }
            result = (result << 16) | group;
        }
        return result;
    }
    if (count != 8) {
        return null;
    }
    var index: u32 = 0;
    while (index < 8) : (index += 1) {
        result = (result << 16) | groups[index];
    }
    assert(count == 8);
    return result;
}

//
// platform(): node's name for the system the program runs on, as process.platform
// gives it.
//
pub fn platform_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const name = node_native.platform_name(rt.platform.os);
    assert(name.len > 0);
    const result = node_shared.text_value(rt, name);
    return node_shared.finish_construct(made, result);
}

//
// release(): the release of the system, as uname gives it. A failure to read it
// throws node's system error for uv_os_uname.
//
pub fn release_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    var buffer: [1024]u8 = undefined;
    const release = platform_module.system_release(&rt.platform, &buffer);
    if (release) |held| {
        return text_from_bytes(rt, held);
    }
    return throw_system_error(rt, "uv_os_uname", 0);
}

//
// tmpdir(): the directory for temporary files, from the environment where node
// reads it there and otherwise the system's own, without a trailing separator but
// for a root directory.
//
pub fn tmpdir_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    var tmpdir_buffer: [4096]u8 = undefined;
    var temp_buffer: [4096]u8 = undefined;
    var tmp_buffer: [4096]u8 = undefined;
    var root_buffer: [4096]u8 = undefined;
    const inputs: TmpDirectoryInputs = .{
        .tmpdir = environment_value(rt, "TMPDIR", &tmpdir_buffer),
        .temp = environment_value(rt, "TEMP", &temp_buffer),
        .tmp = environment_value(rt, "TMP", &tmp_buffer),
        .system_root = environment_value(rt, "SystemRoot", &root_buffer),
    };
    var out_buffer: [8192]u8 = undefined;
    const chosen = tmp_directory_from(rt.platform.os, &inputs, &out_buffer);
    assert(chosen.len > 0);
    const result = text_from_bytes(rt, chosen);
    return node_shared.finish_construct(made, result);
}

//
// The values the temporary directory is chosen from: the environment variables node
// reads, each null when it is not set.
//
pub const TmpDirectoryInputs = struct {
    //
    // The TMPDIR environment variable, read on Linux and macOS.
    //
    tmpdir: ?[]const u8,

    //
    // The TEMP environment variable, read on Windows.
    //
    temp: ?[]const u8,

    //
    // The TMP environment variable, read on Windows.
    //
    tmp: ?[]const u8,

    //
    // The SystemRoot environment variable, read on Windows for the fallback
    // directory under it.
    //
    system_root: ?[]const u8,
};

//
// Chooses the temporary directory for a system from the values node reads, writing it
// into `buffer` and returning it. On Linux and macOS a non-empty TMPDIR wins and
// otherwise the directory is /tmp. On Windows a non-empty TEMP wins, then a non-empty
// TMP, then the temp directory under SystemRoot. One trailing separator is removed,
// but a root directory keeps its separator.
//
pub fn tmp_directory_from(
    os: platform_module.Os,
    inputs: *const TmpDirectoryInputs,
    buffer: []u8,
) []u8 {
    assert(buffer.len > 64);
    switch (os) {
        .linux, .macos => {
            if (inputs.tmpdir) |tmpdir| {
                if (tmpdir.len > 0) {
                    const stripped = strip_one_trailing_separator(tmpdir, '/');
                    const copied = copy_into_buffer(buffer, stripped);
                    if (copied) |held| {
                        return held;
                    }
                }
            }
            const copied = copy_into_buffer(buffer, "/tmp");
            assert(copied != null);
            return copied.?;
        },
        .windows => {
            if (inputs.temp) |temp| {
                if (temp.len > 0) {
                    const held = windows_tmp_directory(buffer, temp);
                    if (held) |path| {
                        return path;
                    }
                }
            }
            if (inputs.tmp) |tmp| {
                if (tmp.len > 0) {
                    const held = windows_tmp_directory(buffer, tmp);
                    if (held) |path| {
                        return path;
                    }
                }
            }
            var root: []const u8 = "C:\\Windows";
            if (inputs.system_root) |system_root| {
                if (system_root.len > 0) {
                    root = strip_one_trailing_separator(system_root, '\\');
                }
            }
            const joined = join_into_buffer(buffer, root, "\\temp");
            assert(joined != null);
            return joined.?;
        },
    }
}

//
// Writes a Windows temporary directory value into `buffer` with one trailing
// separator removed, keeping the separator of a root directory such as C:\, and
// returns it, or returns null when the value does not fit.
//
pub fn windows_tmp_directory(buffer: []u8, value: []const u8) ?[]u8 {
    assert(buffer.len > 0);
    assert(value.len > 0);
    if (is_windows_root(value)) {
        return copy_into_buffer(buffer, value);
    }
    const stripped = strip_one_windows_separator(value);
    assert(stripped.len > 0);
    return copy_into_buffer(buffer, stripped);
}

//
// Returns whether a Windows path is a root directory, a drive letter, a colon and a
// separator, or a single separator, whose separator tmpdir keeps.
//
pub fn is_windows_root(value: []const u8) bool {
    assert(value.len > 0);
    if (value.len == 1) {
        return value[0] == '\\' or value[0] == '/';
    }
    if (value.len == 3) {
        if (value[1] == ':') {
            return value[2] == '\\' or value[2] == '/';
        }
    }
    return false;
}

//
// Returns `value` with one trailing `separator` removed, keeping the separator when
// the value is the separator alone, as node removes one trailing slash from a
// temporary directory and no more.
//
pub fn strip_one_trailing_separator(value: []const u8, separator: u8) []const u8 {
    assert(value.len > 0);
    assert(separator == '/' or separator == '\\');
    if (value.len > 1) {
        if (value[value.len - 1] == separator) {
            return value[0 .. value.len - 1];
        }
    }
    return value;
}

//
// Returns a Windows path with one trailing separator, a backslash or a slash,
// removed, keeping the separator when the path is the separator alone.
//
pub fn strip_one_windows_separator(value: []const u8) []const u8 {
    assert(value.len > 0);
    if (value.len > 1) {
        const last = value[value.len - 1];
        if (last == '\\' or last == '/') {
            return value[0 .. value.len - 1];
        }
    }
    assert(value.len >= 1);
    return value;
}

//
// totalmem(): the total system memory in bytes.
//
pub fn totalmem_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const bytes = platform_module.total_memory(&rt.platform);
    assert(bytes <= std.math.maxInt(i64));
    return value_module.from_number(@floatFromInt(bytes));
}

//
// type(): the name of the system, as uname gives it.
//
pub fn type_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const name = os_type_name(rt.platform.os);
    assert(name.len > 0);
    return node_shared.text_value(rt, name);
}

//
// userInfo(options): a null-prototype object describing the current user, with the
// user and group ids, the user name, the home directory and the shell, in node's
// order. The shell is null where the system gives none, as on Windows. The encoding
// option names the encoding the three strings are given in, or "buffer" for Buffer
// values; an option node does not know gives the strings in UTF-8, and options that
// are not an object are read for their encoding property as node reads them. A
// failure to describe the user throws node's system error for uv_os_get_passwd.
//
pub fn user_info_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const encoding = try user_info_encoding_argument(rt, argument(call, 0));
    var user: platform_module.UserInfo = undefined;
    if (!platform_module.user_info(&rt.platform, &user)) {
        return throw_system_error(rt, "uv_os_get_passwd", 0);
    }
    assert(user.username_length <= user.username.len);
    assert(user.home_directory_length <= user.home_directory.len);
    const result = object.create_object(rt, null_value);
    const uid = value_module.from_number(@floatFromInt(user.uid));
    node_shared.define_data(rt, result, "uid", uid, attribute.default_data);
    const gid = value_module.from_number(@floatFromInt(user.gid));
    node_shared.define_data(rt, result, "gid", gid, attribute.default_data);
    const username = fixed_text(&user.username, user.username_length);
    const username_value = try convert_user_info_text(rt, state, username, encoding);
    node_shared.define_data(rt, result, "username", username_value, attribute.default_data);
    const home = fixed_text(&user.home_directory, user.home_directory_length);
    const home_value = try convert_user_info_text(rt, state, home, encoding);
    node_shared.define_data(rt, result, "homedir", home_value, attribute.default_data);
    if (user.has_shell) {
        assert(user.shell_length <= user.shell.len);
        const shell = fixed_text(&user.shell, user.shell_length);
        const shell_value = try convert_user_info_text(rt, state, shell, encoding);
        node_shared.define_data(rt, result, "shell", shell_value, attribute.default_data);
    } else {
        node_shared.define_data(rt, result, "shell", null_value, attribute.default_data);
    }
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// The encoding userInfo gives its strings in: a Buffer for each, or a string in one
// of the encodings Buffer converts between, as node converts the values it read.
//
pub const UserInfoEncoding = enum {
    buffer,
    utf8,
    ascii,
    latin1,
    hex,
    base64,
    base64url,
    utf16le,
};

//
// Reads the encoding option of userInfo from its argument: the encoding property of
// a value that is not null or undefined, read as JavaScript reads it so a getter
// runs, and UTF-8 for a missing or unknown encoding, as node gives then.
//
pub fn user_info_encoding_argument(rt: *Runtime, options: Value) Thrown!UserInfoEncoding {
    assert(options != value_module.empty_value);
    if (options == undefined_value or options == null_value) {
        return .utf8;
    }
    const encoding = try node_shared.property(rt, options, "encoding");
    if (!value_module.is_string(encoding)) {
        return .utf8;
    }
    var buffer: [64]u8 = undefined;
    const text = encoding_text(rt, encoding, &buffer);
    assert(text.len <= buffer.len);
    return user_info_encoding_from(text);
}

//
// Writes the units of a string value that can name an encoding into `buffer` as
// bytes and returns them, stopping at a zero unit as node's encoding reader does. A
// unit past ASCII or a string longer than the buffer gives a text no encoding name
// matches, so the caller falls back to UTF-8 as node does for an unknown encoding.
//
pub fn encoding_text(rt: *Runtime, value: Value, buffer: []u8) []u8 {
    assert(value_module.is_string(value));
    assert(buffer.len > 0);
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var position: usize = 0;
    while (position < length) : (position += 1) {
        const unit = string.unit_at(units, position);
        if (unit == 0) {
            return buffer[0..position];
        }
        if (unit > 127 or position >= buffer.len) {
            buffer[0] = '?';
            return buffer[0..1];
        }
        buffer[position] = @intCast(unit);
    }
    assert(position == length);
    return buffer[0..position];
}

//
// Returns the encoding a name gives userInfo, matching the name without regard to
// case as node matches it, and UTF-8 for a name node does not know.
//
pub fn user_info_encoding_from(text: []const u8) UserInfoEncoding {
    assert(text.len <= 64);
    var lowered: [64]u8 = undefined;
    assert(text.len <= lowered.len);
    for (text, 0..) |character, index| {
        lowered[index] = std.ascii.toLower(character);
    }
    const name = lowered[0..text.len];
    if (std.mem.eql(u8, name, "buffer")) {
        return .buffer;
    }
    if (std.mem.eql(u8, name, "ascii")) {
        return .ascii;
    }
    if (std.mem.eql(u8, name, "latin1") or std.mem.eql(u8, name, "binary")) {
        return .latin1;
    }
    if (std.mem.eql(u8, name, "hex")) {
        return .hex;
    }
    if (std.mem.eql(u8, name, "base64")) {
        return .base64;
    }
    if (std.mem.eql(u8, name, "base64url")) {
        return .base64url;
    }
    if (std.mem.eql(u8, name, "utf16le") or std.mem.eql(u8, name, "utf-16le")) {
        return .utf16le;
    }
    if (std.mem.eql(u8, name, "ucs2") or std.mem.eql(u8, name, "ucs-2")) {
        return .utf16le;
    }
    return .utf8;
}

//
// Returns the name Buffer knows an encoding by, for converting a userInfo value
// through Buffer. The buffer encoding itself has no such name and is not converted.
//
pub fn buffer_encoding_name(encoding: UserInfoEncoding) []const u8 {
    switch (encoding) {
        .buffer => {
            return "buffer";
        },
        .utf8 => {
            return "utf8";
        },
        .ascii => {
            return "ascii";
        },
        .latin1 => {
            return "latin1";
        },
        .hex => {
            return "hex";
        },
        .base64 => {
            return "base64";
        },
        .base64url => {
            return "base64url";
        },
        .utf16le => {
            return "utf16le";
        },
    }
}

//
// Converts one userInfo string value to the encoding asked for: the string itself
// for UTF-8, a Buffer holding its UTF-8 bytes for the buffer encoding, and for the
// other encodings the string Buffer gives for those bytes in that encoding, as node
// converts the value it read from the system.
//
pub fn convert_user_info_text(
    rt: *Runtime,
    state: Value,
    bytes: []const u8,
    encoding: UserInfoEncoding,
) Thrown!Value {
    assert(value_module.is_object(state));
    const text = text_from_bytes(rt, bytes);
    if (encoding == .utf8) {
        return text;
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    assert(value_module.is_object(buffer));
    const utf8 = node_shared.text_value(rt, "utf8");
    const made = try node_shared.call_method(rt, buffer, "from", &.{ text, utf8 });
    assert(value_module.is_object(made));
    if (encoding == .buffer) {
        return made;
    }
    const name = node_shared.text_value(rt, buffer_encoding_name(encoding));
    const converted = try node_shared.call_method(rt, made, "toString", &.{name});
    assert(value_module.is_string(converted));
    return converted;
}

//
// uptime(): the seconds the system has been running, with their fraction away from
// Windows.
//
pub fn uptime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const seconds = platform_module.uptime_seconds(&rt.platform);
    assert(seconds >= 0);
    const result = value_module.from_number(seconds);
    return node_shared.finish_construct(made, result);
}

//
// version(): the version of the system kernel, as uname gives it. A failure to read
// it throws node's system error for uv_os_uname.
//
pub fn version_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    var buffer: [1024]u8 = undefined;
    const version = platform_module.system_version(&rt.platform, &buffer);
    if (version) |held| {
        return text_from_bytes(rt, held);
    }
    return throw_system_error(rt, "uv_os_uname", 0);
}

//
// machine(): the machine name of the system, as uname gives it, such as x86_64 or
// arm64. A failure to read it throws node's system error for uv_os_uname.
//
pub fn machine_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    var buffer: [1024]u8 = undefined;
    const machine = platform_module.machine_name(&rt.platform, &buffer);
    if (machine) |held| {
        return text_from_bytes(rt, held);
    }
    return throw_system_error(rt, "uv_os_uname", 0);
}

//
// What a system error carries: the errno node reports, the error name and its
// message, worked out from the code the platform layer gave.
//
pub const SystemErrorInfo = struct {
    //
    // The errno value of the error, negative as node reports it.
    //
    errno_value: i32,

    //
    // The error name, such as ESRCH, or UNKNOWN for a code with no name.
    //
    name: []const u8,

    //
    // The message for the name, such as "no such process".
    //
    message: []const u8,
};

//
// The errno name libuv translates a Windows error code to, for the codes the
// priority calls can meet, or null when it translates the code to its
// unknown error. The numbers are the Windows error codes: 5 is access
// denied, and 87 is an invalid parameter, as a pid no process holds gives
// there.
//
pub fn windows_error_name(code: i32) ?[]const u8 {
    assert(code >= 0);
    assert(code <= 100000);
    switch (code) {
        2, 3, 18, 53, 67 => {
            return "ENOENT";
        },
        4 => {
            return "EMFILE";
        },
        5, 19, 32, 33, 65 => {
            return "EACCES";
        },
        6 => {
            return "EBADF";
        },
        8, 14, 1450, 1455 => {
            return "ENOMEM";
        },
        80, 183 => {
            return "EEXIST";
        },
        87, 123 => {
            return "EINVAL";
        },
        1223 => {
            return "ECANCELED";
        },
        1314 => {
            return "EPERM";
        },
        else => {
            return null;
        },
    }
}

//
// The system error code a negative pid gives. Node passes a negative pid to
// the system as a process group on Linux and macOS, which the platform layer
// does not read or set, so the call fails as it does for a group no process
// holds. On Windows node gives the invalid parameter error the system gives
// for the pid read as a process id there. The code is in the form the
// platform layer gives: an errno on Linux and macOS, and a Windows error
// code on Windows.
//
pub fn negative_pid_code(os: platform_module.Os) i32 {
    assert(os == .linux or os == .macos or os == .windows);
    assert(@intFromEnum(os) < 3);
    switch (os) {
        .linux, .macos => {
            return 3;
        },
        .windows => {
            return 87;
        },
    }
}

//
// Works out what a system error carries from a code the platform layer gave: a
// negative code past the system values is a libuv code and is named from the libuv
// table. A system value is an errno on Linux and macOS, named from the
// system's errno table and reported with its sign reversed, as node reports
// it, and a Windows error code on Windows, translated as libuv translates
// it. A code of zero, and a code with no name, give the UNKNOWN error.
//
pub fn system_error_info(os: platform_module.Os, code: i32) SystemErrorInfo {
    assert(code != std.math.minInt(i32));
    if (code < -1000) {
        const name = libuv_error_name(code);
        if (name) |held| {
            return system_error_named(code, held);
        }
        return system_error_named(code, "UNKNOWN");
    }
    if (code == 0) {
        return system_error_named(0, "UNKNOWN");
    }
    const magnitude: i32 = @intCast(@abs(code));
    if (os == .windows) {
        // The platform layer gives a Windows error code on Windows, as the
        // system calls it makes report one, and libuv translates those to
        // its own codes before node names them, so the translation is
        // repeated here for the codes a priority call can meet. A code with
        // no translation is the unknown error libuv gives for it.
        const name = windows_error_name(magnitude);
        if (name) |held| {
            const libuv_code = libuv_error_code(held).?;
            return system_error_named(libuv_code, held);
        }
        return system_error_named(-4094, "UNKNOWN");
    }
    const name = errno_name_for_value(os, magnitude);
    if (name) |held| {
        return system_error_named(-magnitude, held);
    }
    return system_error_named(-magnitude, "UNKNOWN");
}

//
// Builds the carried values of a system error from its errno and name, taking the
// message from the message table and giving an unknown name the unknown message.
//
pub fn system_error_named(errno_value: i32, name: []const u8) SystemErrorInfo {
    assert(name.len > 0);
    const message = error_message_for_name(name);
    if (message) |held| {
        const info: SystemErrorInfo = .{
            .errno_value = errno_value,
            .name = name,
            .message = held,
        };
        return info;
    }
    const info: SystemErrorInfo = .{
        .errno_value = errno_value,
        .name = name,
        .message = "unknown error",
    };
    assert(info.message.len > 0);
    return info;
}

//
// Returns the first error name with a value on a system, or null when the system
// defines no name with that value. Where two names share a value the first in node's
// order is the name, such as EAGAIN for the value EWOULDBLOCK shares on Linux.
//
pub fn errno_name_for_value(os: platform_module.Os, value: i32) ?[]const u8 {
    assert(value > 0);
    for (errno_constants) |entry| {
        const held = constant_value(entry, os);
        if (held) |defined| {
            if (defined == value) {
                return entry.name;
            }
        }
    }
    return null;
}

//
// Returns the message for an error name, or null when the table holds none for it.
//
pub fn error_message_for_name(name: []const u8) ?[]const u8 {
    assert(name.len > 0);
    for (error_messages) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.message;
        }
    }
    return null;
}

//
// Returns the error name a libuv code gives, or null when the table holds no name
// for the code.
//
pub fn libuv_error_name(code: i32) ?[]const u8 {
    assert(code < 0);
    for (libuv_error_codes) |entry| {
        if (entry.code == code) {
            return entry.name;
        }
    }
    return null;
}

//
// Returns the libuv code for an error name, or null when libuv does not map it.
//
pub fn libuv_error_code(name: []const u8) ?i32 {
    assert(name.len > 0);
    for (libuv_error_codes) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.code;
        }
    }
    return null;
}

//
// Throws node's system error for a failed call: an Error named SystemError with the
// code ERR_SYSTEM_ERROR, the message naming the call and the error it returned, an
// info object holding the errno, code, message and syscall, and errno and syscall
// accessors reading and writing the info object, as node's error carries them. The
// error's prototype is Error.prototype; node's is the NodeError class of
// node:internal/errors, which that module does not export, so the constructor name
// and the toString form differ from node's.
//
pub fn throw_system_error(rt: *Runtime, syscall: []const u8, code: i32) Thrown {
    assert(syscall.len > 0);
    const made = try make_system_error(rt, syscall, code);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Makes node's system error for a failed call, without throwing it, for
// throw_system_error to throw.
//
pub fn make_system_error(rt: *Runtime, syscall: []const u8, code: i32) Thrown!Value {
    assert(syscall.len > 0);
    const info = system_error_info(rt.platform.os, code);
    assert(info.name.len > 0);
    var message_buffer: [512]u8 = undefined;
    const message = std.fmt.bufPrint(
        &message_buffer,
        "A system error occurred: {s} returned {s} ({s})",
        .{ syscall, info.name, info.message },
    ) catch unreachable;
    const error_constructor = try node_shared.read_global(rt, "Error");
    assert(value_module.is_object(error_constructor));
    const made = try function.construct(rt, error_constructor, &.{}, error_constructor);
    assert(value_module.is_object(made));
    const code_value = node_shared.text_value(rt, "ERR_SYSTEM_ERROR");
    node_shared.define_data(rt, made, "code", code_value, attribute.default_data);
    const name_attributes = attribute.writable | attribute.configurable;
    const name_value = node_shared.text_value(rt, "SystemError");
    node_shared.define_data(rt, made, "name", name_value, name_attributes);
    const message_value = text_from_bytes(rt, message);
    node_shared.define_data(rt, made, "message", message_value, name_attributes);
    const info_object = make_system_error_info_object(rt, syscall, &info);
    const info_attributes = attribute.enumerable | attribute.configurable;
    node_shared.define_data(rt, made, "info", info_object, info_attributes);
    define_info_accessor(rt, made, "errno", system_error_errno_getter, system_error_errno_setter);
    define_info_accessor(
        rt,
        made,
        "syscall",
        system_error_syscall_getter,
        system_error_syscall_setter,
    );
    return made;
}

//
// Makes the info object a system error holds: a null-prototype object with the
// errno, code, message and syscall in node's order, writable, enumerable and
// configurable.
//
pub fn make_system_error_info_object(
    rt: *Runtime,
    syscall: []const u8,
    info: *const SystemErrorInfo,
) Value {
    assert(syscall.len > 0);
    assert(info.name.len > 0);
    const made = object.create_object(rt, null_value);
    const errno_value = value_module.from_number(@floatFromInt(info.errno_value));
    node_shared.define_data(rt, made, "errno", errno_value, attribute.default_data);
    const code_value = node_shared.text_value(rt, info.name);
    node_shared.define_data(rt, made, "code", code_value, attribute.default_data);
    const message_value = node_shared.text_value(rt, info.message);
    node_shared.define_data(rt, made, "message", message_value, attribute.default_data);
    const syscall_value = node_shared.text_value(rt, syscall);
    node_shared.define_data(rt, made, "syscall", syscall_value, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines an enumerable, configurable accessor on a system error whose getter and
// setter, named get and set as node's are, read and write the error's info object.
//
pub fn define_info_accessor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: define.NativeBody,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const getter_function = define.create_function(
        rt,
        getter,
        node_shared.text_value(rt, "get"),
        0,
    );
    const setter_function = define.create_function(
        rt,
        setter,
        node_shared.text_value(rt, "set"),
        1,
    );
    const attributes = attribute.enumerable | attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter_function,
        setter_function,
        attributes,
    );
    assert(object.is_callable(getter_function));
    assert(object.is_callable(setter_function));
}

//
// Returns the info object of the system error a getter or setter was called on, as
// reading its info property gives it.
//
pub fn system_error_info_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.this != value_module.empty_value);
    const info = try node_shared.property(rt, call.this, "info");
    assert(info != value_module.empty_value);
    return info;
}

//
// The errno getter of a system error: the errno its info object holds.
//
pub fn system_error_errno_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const info = try system_error_info_of(rt, call);
    const value = try node_shared.property(rt, info, "errno");
    assert(value != value_module.empty_value);
    return value;
}

//
// The errno setter of a system error: assigns the value to its info object's errno.
//
pub fn system_error_errno_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const info = try system_error_info_of(rt, call);
    try node_shared.set_property(rt, info, "errno", argument(call, 0));
    assert(value_module.is_object(info));
    return undefined_value;
}

//
// The syscall getter of a system error: the syscall its info object holds.
//
pub fn system_error_syscall_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const info = try system_error_info_of(rt, call);
    const value = try node_shared.property(rt, info, "syscall");
    assert(value != value_module.empty_value);
    return value;
}

//
// The syscall setter of a system error: assigns the value to its info object's
// syscall.
//
pub fn system_error_syscall_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const info = try system_error_info_of(rt, call);
    try node_shared.set_property(rt, info, "syscall", argument(call, 0));
    assert(value_module.is_object(info));
    return undefined_value;
}

test {
    _ = @import("node-os.test.zig");
}
