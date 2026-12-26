//
// The libuv error table node's util.getSystemErrorName, util.getSystemErrorMap and
// util.getSystemErrorMessage read, from UV_ERRNO_MAP in deps/uv/include/uv.h of node
// v26.15.0, in that order, with each error's code on each operating system jsn runs on
// as deps/uv/include/uv/errno.h gives it: the negated system errno where the system
// defines the name, and libuv's own negative code where it does not, which is always the
// case on Windows (ENODATA's there is -4024; -9919 is FreeBSD's). The address-lookup
// errors, EOF and UNKNOWN have one code everywhere. Each message is libuv's own, so
// ENOSYS's "function not implemented" is uv_strerror's text, not a gap in jsn.
// node-util.zig builds the functions on this table.
//

const std = @import("std");
const platform_module = @import("../platform.zig");

const assert = std.debug.assert;

//
// One libuv error: its name, the message uv_strerror gives it and its code on each
// operating system.
//
pub const UvError = struct {
    //
    // The error name, such as ENOENT.
    //
    name: []const u8,

    //
    // The message uv_strerror gives, such as "no such file or directory".
    //
    message: []const u8,

    //
    // The error's code on Linux.
    //
    linux: i32,

    //
    // The error's code on macOS.
    //
    macos: i32,

    //
    // The error's code on Windows.
    //
    windows: i32,
};

//
// The errors of UV_ERRNO_MAP, in its order.
//
pub const uv_errors = [_]UvError{
    .{ .name = "E2BIG", .message = "argument list too long", .linux = -7, .macos = -7, .windows = -4093 },
    .{ .name = "EACCES", .message = "permission denied", .linux = -13, .macos = -13, .windows = -4092 },
    .{ .name = "EADDRINUSE", .message = "address already in use", .linux = -98, .macos = -48, .windows = -4091 },
    .{ .name = "EADDRNOTAVAIL", .message = "address not available", .linux = -99, .macos = -49, .windows = -4090 },
    .{ .name = "EAFNOSUPPORT", .message = "address family not supported", .linux = -97, .macos = -47, .windows = -4089 },
    .{ .name = "EAGAIN", .message = "resource temporarily unavailable", .linux = -11, .macos = -35, .windows = -4088 },
    .{ .name = "EAI_ADDRFAMILY", .message = "address family not supported", .linux = -3000, .macos = -3000, .windows = -3000 },
    .{ .name = "EAI_AGAIN", .message = "temporary failure", .linux = -3001, .macos = -3001, .windows = -3001 },
    .{ .name = "EAI_BADFLAGS", .message = "bad ai_flags value", .linux = -3002, .macos = -3002, .windows = -3002 },
    .{ .name = "EAI_BADHINTS", .message = "invalid value for hints", .linux = -3013, .macos = -3013, .windows = -3013 },
    .{ .name = "EAI_CANCELED", .message = "request canceled", .linux = -3003, .macos = -3003, .windows = -3003 },
    .{ .name = "EAI_FAIL", .message = "permanent failure", .linux = -3004, .macos = -3004, .windows = -3004 },
    .{ .name = "EAI_FAMILY", .message = "ai_family not supported", .linux = -3005, .macos = -3005, .windows = -3005 },
    .{ .name = "EAI_MEMORY", .message = "out of memory", .linux = -3006, .macos = -3006, .windows = -3006 },
    .{ .name = "EAI_NODATA", .message = "no address", .linux = -3007, .macos = -3007, .windows = -3007 },
    .{ .name = "EAI_NONAME", .message = "unknown node or service", .linux = -3008, .macos = -3008, .windows = -3008 },
    .{ .name = "EAI_OVERFLOW", .message = "argument buffer overflow", .linux = -3009, .macos = -3009, .windows = -3009 },
    .{ .name = "EAI_PROTOCOL", .message = "resolved protocol is unknown", .linux = -3014, .macos = -3014, .windows = -3014 },
    .{ .name = "EAI_SERVICE", .message = "service not available for socket type", .linux = -3010, .macos = -3010, .windows = -3010 },
    .{ .name = "EAI_SOCKTYPE", .message = "socket type not supported", .linux = -3011, .macos = -3011, .windows = -3011 },
    .{ .name = "EALREADY", .message = "connection already in progress", .linux = -114, .macos = -37, .windows = -4084 },
    .{ .name = "EBADF", .message = "bad file descriptor", .linux = -9, .macos = -9, .windows = -4083 },
    .{ .name = "EBUSY", .message = "resource busy or locked", .linux = -16, .macos = -16, .windows = -4082 },
    .{ .name = "ECANCELED", .message = "operation canceled", .linux = -125, .macos = -89, .windows = -4081 },
    .{ .name = "ECHARSET", .message = "invalid Unicode character", .linux = -4080, .macos = -4080, .windows = -4080 },
    .{ .name = "ECONNABORTED", .message = "software caused connection abort", .linux = -103, .macos = -53, .windows = -4079 },
    .{ .name = "ECONNREFUSED", .message = "connection refused", .linux = -111, .macos = -61, .windows = -4078 },
    .{ .name = "ECONNRESET", .message = "connection reset by peer", .linux = -104, .macos = -54, .windows = -4077 },
    .{ .name = "EDESTADDRREQ", .message = "destination address required", .linux = -89, .macos = -39, .windows = -4076 },
    .{ .name = "EEXIST", .message = "file already exists", .linux = -17, .macos = -17, .windows = -4075 },
    .{ .name = "EFAULT", .message = "bad address in system call argument", .linux = -14, .macos = -14, .windows = -4074 },
    .{ .name = "EFBIG", .message = "file too large", .linux = -27, .macos = -27, .windows = -4036 },
    .{ .name = "EHOSTUNREACH", .message = "host is unreachable", .linux = -113, .macos = -65, .windows = -4073 },
    .{ .name = "EINTR", .message = "interrupted system call", .linux = -4, .macos = -4, .windows = -4072 },
    .{ .name = "EINVAL", .message = "invalid argument", .linux = -22, .macos = -22, .windows = -4071 },
    .{ .name = "EIO", .message = "i/o error", .linux = -5, .macos = -5, .windows = -4070 },
    .{ .name = "EISCONN", .message = "socket is already connected", .linux = -106, .macos = -56, .windows = -4069 },
    .{ .name = "EISDIR", .message = "illegal operation on a directory", .linux = -21, .macos = -21, .windows = -4068 },
    .{ .name = "ELOOP", .message = "too many symbolic links encountered", .linux = -40, .macos = -62, .windows = -4067 },
    .{ .name = "EMFILE", .message = "too many open files", .linux = -24, .macos = -24, .windows = -4066 },
    .{ .name = "EMSGSIZE", .message = "message too long", .linux = -90, .macos = -40, .windows = -4065 },
    .{ .name = "ENAMETOOLONG", .message = "name too long", .linux = -36, .macos = -63, .windows = -4064 },
    .{ .name = "ENETDOWN", .message = "network is down", .linux = -100, .macos = -50, .windows = -4063 },
    .{ .name = "ENETUNREACH", .message = "network is unreachable", .linux = -101, .macos = -51, .windows = -4062 },
    .{ .name = "ENFILE", .message = "file table overflow", .linux = -23, .macos = -23, .windows = -4061 },
    .{ .name = "ENOBUFS", .message = "no buffer space available", .linux = -105, .macos = -55, .windows = -4060 },
    .{ .name = "ENODEV", .message = "no such device", .linux = -19, .macos = -19, .windows = -4059 },
    .{ .name = "ENOENT", .message = "no such file or directory", .linux = -2, .macos = -2, .windows = -4058 },
    .{ .name = "ENOMEM", .message = "not enough memory", .linux = -12, .macos = -12, .windows = -4057 },
    .{ .name = "ENONET", .message = "machine is not on the network", .linux = -64, .macos = -4056, .windows = -4056 },
    .{ .name = "ENOPROTOOPT", .message = "protocol not available", .linux = -92, .macos = -42, .windows = -4035 },
    .{ .name = "ENOSPC", .message = "no space left on device", .linux = -28, .macos = -28, .windows = -4055 },
    .{ .name = "ENOSYS", .message = "function not implemented", .linux = -38, .macos = -78, .windows = -4054 },
    .{ .name = "ENOTCONN", .message = "socket is not connected", .linux = -107, .macos = -57, .windows = -4053 },
    .{ .name = "ENOTDIR", .message = "not a directory", .linux = -20, .macos = -20, .windows = -4052 },
    .{ .name = "ENOTEMPTY", .message = "directory not empty", .linux = -39, .macos = -66, .windows = -4051 },
    .{ .name = "ENOTSOCK", .message = "socket operation on non-socket", .linux = -88, .macos = -38, .windows = -4050 },
    .{ .name = "ENOTSUP", .message = "operation not supported on socket", .linux = -95, .macos = -45, .windows = -4049 },
    .{ .name = "EOVERFLOW", .message = "value too large for defined data type", .linux = -75, .macos = -84, .windows = -4026 },
    .{ .name = "EPERM", .message = "operation not permitted", .linux = -1, .macos = -1, .windows = -4048 },
    .{ .name = "EPIPE", .message = "broken pipe", .linux = -32, .macos = -32, .windows = -4047 },
    .{ .name = "EPROTO", .message = "protocol error", .linux = -71, .macos = -100, .windows = -4046 },
    .{ .name = "EPROTONOSUPPORT", .message = "protocol not supported", .linux = -93, .macos = -43, .windows = -4045 },
    .{ .name = "EPROTOTYPE", .message = "protocol wrong type for socket", .linux = -91, .macos = -41, .windows = -4044 },
    .{ .name = "ERANGE", .message = "result too large", .linux = -34, .macos = -34, .windows = -4034 },
    .{ .name = "EROFS", .message = "read-only file system", .linux = -30, .macos = -30, .windows = -4043 },
    .{ .name = "ESHUTDOWN", .message = "cannot send after transport endpoint shutdown", .linux = -108, .macos = -58, .windows = -4042 },
    .{ .name = "ESPIPE", .message = "invalid seek", .linux = -29, .macos = -29, .windows = -4041 },
    .{ .name = "ESRCH", .message = "no such process", .linux = -3, .macos = -3, .windows = -4040 },
    .{ .name = "ETIMEDOUT", .message = "connection timed out", .linux = -110, .macos = -60, .windows = -4039 },
    .{ .name = "ETXTBSY", .message = "text file is busy", .linux = -26, .macos = -26, .windows = -4038 },
    .{ .name = "EXDEV", .message = "cross-device link not permitted", .linux = -18, .macos = -18, .windows = -4037 },
    .{ .name = "UNKNOWN", .message = "unknown error", .linux = -4094, .macos = -4094, .windows = -4094 },
    .{ .name = "EOF", .message = "end of file", .linux = -4095, .macos = -4095, .windows = -4095 },
    .{ .name = "ENXIO", .message = "no such device or address", .linux = -6, .macos = -6, .windows = -4033 },
    .{ .name = "EMLINK", .message = "too many links", .linux = -31, .macos = -31, .windows = -4032 },
    .{ .name = "EHOSTDOWN", .message = "host is down", .linux = -112, .macos = -64, .windows = -4031 },
    .{ .name = "EREMOTEIO", .message = "remote I/O error", .linux = -121, .macos = -4030, .windows = -4030 },
    .{ .name = "ENOTTY", .message = "inappropriate ioctl for device", .linux = -25, .macos = -25, .windows = -4029 },
    .{ .name = "EFTYPE", .message = "inappropriate file type or format", .linux = -4028, .macos = -79, .windows = -4028 },
    .{ .name = "EILSEQ", .message = "illegal byte sequence", .linux = -84, .macos = -92, .windows = -4027 },
    .{ .name = "ESOCKTNOSUPPORT", .message = "socket type not supported", .linux = -94, .macos = -44, .windows = -4025 },
    .{ .name = "ENODATA", .message = "no data available", .linux = -61, .macos = -96, .windows = -4024 },
    .{ .name = "EUNATCH", .message = "protocol driver not attached", .linux = -49, .macos = -4023, .windows = -4023 },
    .{ .name = "ENOEXEC", .message = "exec format error", .linux = -8, .macos = -8, .windows = -4022 },
};

//
// Returns `entry`'s code on `os`.
//
pub fn code_on(entry: UvError, os: platform_module.Os) i32 {
    const code = switch (os) {
        .linux => entry.linux,
        .macos => entry.macos,
        .windows => entry.windows,
    };
    assert(code < 0);
    return code;
}

//
// Returns the entry node's error map gives for `code` on `os`, or null when no entry has
// that code. The map is built in table order with Map.prototype.set, so of two entries
// with one code the later one is kept, as it is here.
//
pub fn find_by_code(code: i64, os: platform_module.Os) ?UvError {
    var found: ?UvError = null;
    for (uv_errors) |entry| {
        if (code_on(entry, os) == code) {
            found = entry;
        }
    }
    return found;
}

//
// Returns the message uv_strerror_r gives for `code` on `os`, written into `buffer`
// when the code has no entry, as "Unknown system error <code>".
//
pub fn message_for(code: i32, os: platform_module.Os, buffer: []u8) []const u8 {
    assert(buffer.len >= 32);
    for (uv_errors) |entry| {
        if (code_on(entry, os) == code) {
            return entry.message;
        }
    }
    return std.fmt.bufPrint(buffer, "Unknown system error {d}", .{code}) catch unreachable;
}
