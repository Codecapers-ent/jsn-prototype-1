//
// Gives the runtime its only access to the operating system: the standard streams, mapping
// and protecting pages, the clocks, sleeping, random bytes, the local time zone, the
// program's arguments and environment, the process operations process.* needs, signals,
// the file operations node:fs needs, the socket operations node:net and the UDP
// exchange node:dns need and ending the
// process. Linux is reached by raw system calls in platform-linux.zig.
// macOS and Windows are reached through a table of library function addresses that the
// executable's startup code passes to jsn_runtime_start, because neither has a stable system call
// interface: the executable writers import exactly the functions named in macos_imports and
// windows_imports, in that order, and put their addresses in the table.
//
// The table on macOS lists libSystem functions, called with the C calling convention. The table on
// Windows lists functions from kernel32.dll, ProcessPrng from bcryptprimitives.dll and the
// socket functions from ws2_32.dll, called with the Microsoft x64 calling convention. Each
// entry is the 64-bit address the loader bound.
//

const std = @import("std");
const platform_linux = @import("platform-linux.zig");
const platform_macos = @import("platform-macos.zig");
const platform_windows = @import("platform-windows.zig");

const assert = std.debug.assert;

//
// The operating system the executable runs on, as the startup code passes it.
//
pub const Os = enum(u64) {
    linux = 0,
    macos = 1,
    windows = 2,
};

//
// The standard streams: standard_input is read for process.stdin, and console.log,
// console.error and the uncaught error report write to the other two. The values are the
// file descriptors of Linux and macOS.
//
pub const Stream = enum(u32) {
    standard_input = 0,
    standard_output = 1,
    standard_error = 2,
};

//
// A library function the executable imports for the runtime: the library that defines it and
// its symbol name.
//
pub const ImportedFunction = struct {
    //
    // The library file: libSystem's install name on macOS, the DLL name on Windows.
    //
    library: []const u8,

    //
    // The symbol name the loader binds.
    //
    name: []const u8,
};

//
// The install name of libSystem, which every macOS program links.
//
pub const libsystem_path = "/usr/lib/libSystem.B.dylib";

//
// The milliseconds one processor has spent in each state since the system started, for
// os.cpus. Windows and macOS report no interrupt time separate from system time in the counts
// node reads, so interrupt is the interrupt count where the system gives one and zero elsewhere.
//
pub const CpuTimes = struct {
    //
    // Milliseconds running user code.
    //
    user: u64,

    //
    // Milliseconds running user code at a lowered priority. Zero on Windows, which has no
    // separate count.
    //
    nice: u64,

    //
    // Milliseconds running kernel code.
    //
    system: u64,

    //
    // Milliseconds idle.
    //
    idle: u64,

    //
    // Milliseconds handling interrupts, where the system counts them separately.
    //
    interrupt: u64,
};

//
// One processor as os.cpus reports it: its model name, its speed and its times. The model is
// WTF-8 in model[0..model_length], without a zero byte, cut short when it does not fit.
//
pub const CpuInfo = struct {
    //
    // The model name bytes.
    //
    model: [128]u8,

    //
    // How many bytes of model the name uses.
    //
    model_length: u32,

    //
    // The speed in megahertz, or zero when the system does not report one, as on Apple
    // silicon and on Linux processors whose frequency the kernel does not publish.
    //
    speed_mhz: u32,

    //
    // The times of this processor.
    //
    times: CpuTimes,
};

//
// The user the process runs as, for os.userInfo. The strings are WTF-8 in the first
// *_length bytes of each array, without a zero byte, cut short when they do not fit. On
// Windows uid and gid are -1 and has_shell is false, as node reports there.
//
pub const UserInfo = struct {
    //
    // The user id, or -1 on Windows.
    //
    uid: i64,

    //
    // The group id, or -1 on Windows.
    //
    gid: i64,

    //
    // The user name bytes.
    //
    username: [256]u8,

    //
    // How many bytes of username the name uses.
    //
    username_length: u32,

    //
    // The home directory path bytes.
    //
    home_directory: [1024]u8,

    //
    // How many bytes of home_directory the path uses.
    //
    home_directory_length: u32,

    //
    // The shell path bytes.
    //
    shell: [1024]u8,

    //
    // How many bytes of shell the path uses.
    //
    shell_length: u32,

    //
    // Whether the system names a shell for the user. False on Windows.
    //
    has_shell: bool,
};

//
// The family of a network address, holding the IP version number. The socket interfaces
// number the families differently: AF_INET is 2 on Linux, macOS and Windows, and AF_INET6
// is 10 on Linux, 30 on macOS and 23 on Windows. The platform code translates, so this
// type always holds 4 or 6.
//
pub const AddressFamily = enum(u32) {
    ipv4 = 4,
    ipv6 = 6,
};

//
// One address of one network interface, for os.networkInterfaces. The strings are WTF-8 in
// the first *_length bytes of each array, without a zero byte. The mac address is always the
// 17 characters of "aa:bb:cc:dd:ee:ff" in mac[0..17], all zeroes when the interface has none,
// as a loopback interface does not.
//
pub const NetworkAddress = struct {
    //
    // The interface name bytes, such as "eth0" on Linux and macOS or "Ethernet" on Windows.
    //
    interface_name: [64]u8,

    //
    // How many bytes of interface_name the name uses.
    //
    interface_name_length: u32,

    //
    // The address text bytes, dotted decimal for IPv4 and colon hexadecimal for IPv6.
    //
    address: [64]u8,

    //
    // How many bytes of address the text uses.
    //
    address_length: u32,

    //
    // The netmask text bytes, in the same form as the address.
    //
    netmask: [64]u8,

    //
    // How many bytes of netmask the text uses.
    //
    netmask_length: u32,

    //
    // The mac address text, 17 characters.
    //
    mac: [18]u8,

    //
    // Whether the address is IPv4 or IPv6.
    //
    family: AddressFamily,

    //
    // Whether the interface is a loopback interface.
    //
    internal: bool,

    //
    // The IPv6 scope id, the interface index for a link-local address and zero otherwise.
    // Always zero for IPv4.
    //
    scope_id: u32,
};

//
// One DNS server address, parsed from the numeric text node:dns keeps for a server, for
// dns_exchange. parse_dns_server_address fills it.
//
pub const DnsServerAddress = struct {
    //
    // Whether the address is IPv4 or IPv6.
    //
    family: AddressFamily,

    //
    // The address bytes in network order: the first four for IPv4, with the rest zero, and
    // all sixteen for IPv6.
    //
    address: [16]u8,

    //
    // The IPv6 scope id from a "%<number>" suffix, the interface index for a link-local
    // address. Zero when the text has no suffix, and always zero for IPv4.
    //
    scope_id: u32,
};

//
// The result of reading a process priority: the priority, from -20 to 19, or the system error
// number that stopped the read, an errno on Linux and macOS and a Windows error code on
// Windows, so os.getPriority can throw the error node throws.
//
pub const PriorityResult = union(enum) {
    value: i32,
    system_error: i32,
};

//
// The result of get_groups: how many supplementary group ids it read, or the error number that
// stopped the read.
//
pub const GroupsResult = union(enum) {
    count: u32,
    system_error: i32,
};

//
// The file status file_stat_path and file_stat_fd fill, for the fs.Stats node:fs builds.
// The mode holds the file type bits and the permission bits in POSIX form on every
// operating system. Windows has no such mode, so the platform code builds one from the
// file attributes and the reparse tag: 0o040000 for a directory, 0o100000 for a file and
// 0o120000 for a symbolic link, with 0o777 permission bits, or 0o555 when the read-only
// attribute is set. The times are nanoseconds since 1970-01-01T00:00:00Z. Windows reports
// the creation time as the birth time and the last write time as both the modification
// time and the status change time, and zero for uid and gid.
//
pub const FileStat = struct {
    //
    // The device the file is on, in the form the operating system reports it: the encoded
    // device number on Linux, the device id on macOS and the volume serial number on
    // Windows.
    //
    dev: u64,

    //
    // The file serial number on its device: the inode number on Linux and macOS and the
    // file index on Windows.
    //
    ino: u64,

    //
    // The file type bits and permission bits, in POSIX form.
    //
    mode: u32,

    //
    // How many hard links name the file.
    //
    nlink: u64,

    //
    // The user id of the owner, or zero on Windows.
    //
    uid: u32,

    //
    // The group id of the owner, or zero on Windows.
    //
    gid: u32,

    //
    // The device number of a device file, encoded as dev is, and zero for other files on
    // Windows.
    //
    rdev: u64,

    //
    // The size of the file in bytes. For a symbolic link read without following it, the
    // length of its target path in bytes, as POSIX reports it.
    //
    size: i64,

    //
    // The block size the operating system reports for input and output on the file. On
    // Windows it is 4096, the value node reports there.
    //
    blksize: i64,

    //
    // How many 512-byte blocks the file uses. On Windows it is the size rounded up to
    // whole 512-byte blocks, as node reports there.
    //
    blocks: i64,

    //
    // The last access time, in nanoseconds since the epoch.
    //
    atime_ns: i64,

    //
    // The last modification time, in nanoseconds since the epoch.
    //
    mtime_ns: i64,

    //
    // The last status change time, in nanoseconds since the epoch. On Windows it is the
    // modification time, which is what node reports there.
    //
    ctime_ns: i64,

    //
    // The creation time, in nanoseconds since the epoch, when has_birthtime is set.
    //
    birthtime_ns: i64,

    //
    // Whether the operating system reported a creation time. Linux reports one only when
    // the file system keeps it, so it can be false there; macOS and Windows report one.
    //
    has_birthtime: bool,
};

//
// The file system status file_statfs fills, for the fs.StatFs node:fs builds. The block
// counts are in units of bsize bytes. Windows reports no file counts and no type, so
// files, ffree and type are zero there, as node reports there.
//
pub const StatFs = struct {
    //
    // The file system type number the operating system reports, or zero on Windows.
    //
    type: i64,

    //
    // The block size the counts below are in, in bytes.
    //
    bsize: i64,

    //
    // How many blocks the file system holds.
    //
    blocks: i64,

    //
    // How many blocks are free.
    //
    bfree: i64,

    //
    // How many blocks an unprivileged user may still use.
    //
    bavail: i64,

    //
    // How many file nodes the file system holds, or zero on Windows.
    //
    files: i64,

    //
    // How many file nodes are free, or zero on Windows.
    //
    ffree: i64,
};

//
// One entry file_read_directory reads from a directory, for the fs.Dirent node:fs builds.
// The entry name is written into the caller's buffer and name_length records how many
// bytes it uses, without a zero byte. When the name does not fit, the call fails, name_length
// holds the length the name needs and the entry is kept for the next call, so the caller
// can call again with a longer buffer.
//
pub const DirectoryEntry = struct {
    //
    // How many bytes of the caller's buffer the entry name uses, or needs when the call
    // failed because the buffer was too short.
    //
    name_length: u32,

    //
    // The file type bits of the entry in POSIX form, the 0o170000 bits of a mode, or
    // zero when the operating system did not report a type.
    //
    type_mode: u32,
};

//
// The flags file_open takes, one bit each, for the open flags node:fs translates from its
// flag strings. file_open_read and file_open_write together open the file for reading and
// writing; one of them must be set. The other bits ask for appending, creating the file
// when it is missing, cutting it to no bytes, failing when it exists, writing through to
// the device on every write, writing the data through without the metadata, opening a
// directory and refusing to follow a symbolic link. A bit outside these is an error.
//
pub const file_open_read: u32 = 1;
pub const file_open_write: u32 = 2;
pub const file_open_append: u32 = 4;
pub const file_open_create: u32 = 8;
pub const file_open_truncate: u32 = 16;
pub const file_open_exclusive: u32 = 32;
pub const file_open_sync: u32 = 64;
pub const file_open_datasync: u32 = 128;
pub const file_open_directory: u32 = 256;
pub const file_open_nofollow: u32 = 512;

//
// Every file_open flag bit together, so the platform code can refuse a bit it does not
// know instead of dropping it. The value is the sum of the ten bits above.
//
pub const file_open_flags_all: u32 = 1023;

//
// The longest path, in bytes, the file functions accept. A path is copied into a buffer
// of this size with its zero byte, so a path of this length or longer fails with the
// operating system's name-too-long error. The size is twice the 4096-byte path limit
// Linux and macOS apply, so every path those systems accept fits.
//
pub const file_path_buffer_length: u32 = 8192;

//
// One endpoint of a socket, for the socket functions below. The family is 4 for IPv4, 6
// for IPv6 and 0 for a Unix domain path. For IPv4 and IPv6 the address is in bytes, in
// network order: the first four bytes for IPv4 and all sixteen for IPv6, with the rest
// zero. The port is in host order, from 0 to 65535. The flow label and scope id belong
// to IPv6 and are zero for IPv4; the scope id names the interface of a link-local
// address. For a Unix domain endpoint the path is path[0..path_length], without a zero
// byte after it; a path whose first byte is zero is a Linux abstract address, whose
// remaining bytes are the name. The fields a family does not use are zero in an endpoint
// the platform code fills, and are ignored in an endpoint the caller passes.
//
pub const SocketEndpoint = struct {
    //
    // The address family: 4, 6 or 0 for a Unix domain path.
    //
    family: u32,

    //
    // The port in host order, from 0 to 65535. Zero for a Unix domain endpoint.
    //
    port: u32,

    //
    // The address bytes in network order: four used for IPv4, sixteen for IPv6.
    //
    bytes: [16]u8,

    //
    // The IPv6 flow label, from 0 to 1048575. Zero for IPv4 and Unix domain endpoints.
    //
    flowlabel: u32,

    //
    // The IPv6 scope id, the interface index of a link-local address, or zero.
    //
    scope_id: u32,

    //
    // The Unix domain path bytes, path_length of them.
    //
    path: [108]u8,

    //
    // How many bytes of path the Unix domain path uses, from 0 to 108. Zero for IPv4
    // and IPv6 endpoints, and for a Unix domain endpoint with no name.
    //
    path_length: u32,
};

//
// The readiness bits socket_poll takes in wanted and fills in ready, one bit each:
// reading would return data or the end of the stream, writing would take data, and an
// error or a hangup is waiting. The error bit is reported whether or not it is wanted,
// as poll reports POLLERR, POLLHUP and POLLNVAL without being asked. A hangup sets the
// read bit as well as the error bit, so a caller reading on the read bit sees the end
// of the stream.
//
pub const socket_poll_read: u32 = 1;
pub const socket_poll_write: u32 = 2;
pub const socket_poll_error: u32 = 4;

//
// Every socket_poll bit together, so the platform code can refuse a bit it does not
// know instead of dropping it. The value is the sum of the three bits above.
//
pub const socket_poll_bits_all: u32 = 7;

//
// One socket socket_poll waits on: the handle socket_open or socket_accept returned,
// the readiness bits wanted and the readiness bits the wait found. ready is set to zero
// before the wait, so a failed wait leaves no value from an earlier call in it.
//
pub const SocketPoll = struct {
    //
    // The socket handle.
    //
    handle: i64,

    //
    // The socket_poll bits the caller waits for.
    //
    wanted: u32,

    //
    // The socket_poll bits that are ready, filled by socket_poll.
    //
    ready: u32,
};

//

//
// A time split into whole seconds and the nanoseconds past them, in the form the POSIX
// timespec the platform code passes to the operating system holds. The nanoseconds run
// from 0 to 999,999,999, also for a time before the epoch, so the seconds are the floor.
//
pub const TimespecParts = struct {
    //
    // Whole seconds since the epoch, rounded towards negative infinity.
    //
    seconds: i64,

    //
    // Nanoseconds past the seconds, from 0 to 999,999,999.
    //
    nanoseconds: i64,
};

//
// Splits nanoseconds since the epoch into seconds and nanoseconds, for the utimens calls
// of Linux and macOS.
//
pub fn timespec_parts(nanoseconds_since_epoch: i64) TimespecParts {
    const seconds = @divFloor(nanoseconds_since_epoch, std.time.ns_per_s);
    const nanoseconds = nanoseconds_since_epoch - seconds * std.time.ns_per_s;
    assert(nanoseconds >= 0);
    assert(nanoseconds < std.time.ns_per_s);
    return .{
        .seconds = seconds,
        .nanoseconds = nanoseconds,
    };
}

//
// Joins seconds and nanoseconds since the epoch into one nanosecond count, for the file
// times Linux and macOS report. A time outside the range an i64 of nanoseconds holds,
// about 1678 to 2262, is cut short at the ends of the range instead of wrapping.
//
pub fn nanoseconds_from_timespec(seconds: i64, nanoseconds: i64) i64 {
    assert(nanoseconds >= -std.time.ns_per_s);
    assert(nanoseconds <= std.time.ns_per_s);
    const wide = @as(i128, seconds) * std.time.ns_per_s + nanoseconds;
    if (wide > std.math.maxInt(i64)) {
        return std.math.maxInt(i64);
    }
    if (wide < std.math.minInt(i64)) {
        return std.math.minInt(i64);
    }
    return @intCast(wide);
}

//
// Returns the POSIX file type bits for a directory entry type of Linux and macOS, the
// DT_ values getdents64 and readdir report: 1 fifo, 2 character device, 4 directory, 6
// block device, 8 regular file, 10 symbolic link and 12 socket. Zero, an unknown type
// and the whiteout type 14 give zero, so the caller reports no type for the entry.
//
pub fn directory_type_mode(entry_type: u32) u32 {
    assert(entry_type <= 255);
    switch (entry_type) {
        1 => {
            return 0o010000;
        },
        2 => {
            return 0o020000;
        },
        4 => {
            return 0o040000;
        },
        6 => {
            return 0o060000;
        },
        8 => {
            return 0o100000;
        },
        10 => {
            return 0o120000;
        },
        12 => {
            return 0o140000;
        },
        else => {
            return 0;
        },
    }
}

//
// Returns whether `endpoint` holds values the socket functions can pass to the operating
// system: a family of 0, 4 or 6, a port a sixteen-bit field holds for IPv4 and IPv6, a
// flow label a twenty-bit field holds for IPv6, and a Unix domain path that fits the
// 108-byte field with no zero byte in it past the first byte, where a zero byte marks a
// Linux abstract address. An empty Unix domain path is accepted only when
// `allow_empty_path` is set, for an endpoint read back from a socket with no name;
// binding and connecting need a path. Fields the family does not use are not checked.
//
pub fn __socket_endpoint_valid(endpoint: *const SocketEndpoint, allow_empty_path: bool) bool {
    if (endpoint.family == 4) {
        return endpoint.port <= 65535;
    }
    if (endpoint.family == 6) {
        if (endpoint.port > 65535) {
            return false;
        }
        return endpoint.flowlabel <= 0x000f_ffff;
    }
    if (endpoint.family != 0) {
        return false;
    }
    if (endpoint.path_length > 108) {
        return false;
    }
    if (endpoint.path_length == 0) {
        return allow_empty_path;
    }
    const path = endpoint.path[0..endpoint.path_length];
    if (std.mem.indexOfScalar(u8, path[1..], 0) != null) {
        return false;
    }
    assert(path.len >= 1);
    return true;
}

//
// A numeric address socket_resolve read from a host text, with the interface name of an
// IPv6 zone, such as the "lo" of "fe80::1%lo", kept apart because turning a name into a
// scope id is an operating system call. scope_name is empty when the zone is a number,
// which is already in the endpoint's scope id, and when there is no zone.
//
pub const SocketNumeric = struct {
    //
    // The endpoint the numeric address names, with the port socket_resolve was given.
    //
    endpoint: SocketEndpoint,

    //
    // The interface name of the zone, a slice of the host text, or empty.
    //
    scope_name: []const u8,
};

//
// Reads one part of an inet_aton address: decimal, octal with a leading zero, or
// hexadecimal with a 0x prefix, as getaddrinfo reads a numeric IPv4 host on Linux, macOS
// and Windows alike. Returns null for empty text, a sign, a digit the base does not hold
// or a value past the largest a part can hold, 0xffffffff for a one-part address.
//
pub fn __socket_aton_part(text: []const u8) ?u32 {
    if (text.len == 0) {
        return null;
    }
    var digits = text;
    var base: u32 = 10;
    if (text.len > 2 and text[0] == '0' and (text[1] == 'x' or text[1] == 'X')) {
        digits = text[2..];
        base = 16;
    } else {
        if (text.len > 1 and text[0] == '0') {
            digits = text[1..];
            base = 8;
        }
    }
    if (digits.len == 0) {
        return null;
    }
    var value: u64 = 0;
    for (digits) |byte| {
        var digit: u32 = 0;
        if (byte >= '0' and byte <= '9') {
            digit = byte - '0';
        } else {
            if (byte >= 'a' and byte <= 'f') {
                digit = byte - 'a' + 10;
            } else {
                if (byte >= 'A' and byte <= 'F') {
                    digit = byte - 'A' + 10;
                } else {
                    return null;
                }
            }
        }
        if (digit >= base) {
            return null;
        }
        value = value * base + digit;
        if (value > 0xffff_ffff) {
            return null;
        }
    }
    assert(value <= 0xffff_ffff);
    return @intCast(value);
}

//
// Reads a numeric IPv4 host in the inet_aton forms getaddrinfo accepts: one to four
// parts separated by dots, where every part but the last is one byte and the last part
// holds the remaining bytes, so "127.1" and "2130706433" both name 127.0.0.1. Returns
// the four address bytes in network order, or null when the text is not such an address,
// which leaves it to be read as a host name.
//
pub fn __socket_parse_ipv4(host: []const u8) ?[4]u8 {
    assert(host.len < (1 << 32));
    var parts: [4]u32 = .{ 0, 0, 0, 0 };
    var part_count: u32 = 0;
    var start: u32 = 0;
    var index: u32 = 0;
    while (index <= host.len) {
        if (index == host.len or host[index] == '.') {
            if (part_count >= 4) {
                return null;
            }
            const part = __socket_aton_part(host[start..index]) orelse return null;
            parts[part_count] = part;
            part_count += 1;
            start = index + 1;
        }
        index += 1;
    }
    assert(part_count >= 1);
    assert(part_count <= 4);
    var part_index: u32 = 0;
    while (part_index + 1 < part_count) {
        if (parts[part_index] > 255) {
            return null;
        }
        part_index += 1;
    }
    const last_limit: u64 = @as(u64, 1) << @intCast(8 * (5 - part_count));
    if (parts[part_count - 1] >= last_limit) {
        return null;
    }
    var bytes: [4]u8 = .{ 0, 0, 0, 0 };
    part_index = 0;
    while (part_index + 1 < part_count) {
        bytes[part_index] = @intCast(parts[part_index]);
        part_index += 1;
    }
    var remaining: u32 = parts[part_count - 1];
    var byte_index: u32 = 4;
    while (byte_index > part_count - 1) {
        byte_index -= 1;
        bytes[byte_index] = @intCast(remaining & 0xff);
        remaining >>= 8;
    }
    assert(remaining == 0);
    return bytes;
}

//
// Reads one group of an IPv6 address, one to four hexadecimal digits, and returns its
// value, or null for empty text, a fifth digit or a character that is not a hexadecimal
// digit.
//
pub fn __socket_ipv6_group(text: []const u8) ?u16 {
    if (text.len == 0 or text.len > 4) {
        return null;
    }
    var value: u32 = 0;
    for (text) |byte| {
        var digit: u32 = 0;
        if (byte >= '0' and byte <= '9') {
            digit = byte - '0';
        } else {
            if (byte >= 'a' and byte <= 'f') {
                digit = byte - 'a' + 10;
            } else {
                if (byte >= 'A' and byte <= 'F') {
                    digit = byte - 'A' + 10;
                } else {
                    return null;
                }
            }
        }
        value = value * 16 + digit;
    }
    assert(value <= 0xffff);
    return @intCast(value);
}

//
// Reads the dotted decimal tail of an IPv6 address, such as the "192.0.2.1" of
// "::ffff:192.0.2.1", in the strict four-part decimal form inet_pton takes there, and
// returns the four bytes, or null when the text is not that form. A part with a leading
// zero is refused, as inet_pton refuses it, so the tail is never read as octal.
//
pub fn __socket_ipv6_tail(text: []const u8) ?[4]u8 {
    var bytes: [4]u8 = .{ 0, 0, 0, 0 };
    var part_count: u32 = 0;
    var start: u32 = 0;
    var index: u32 = 0;
    while (index <= text.len) {
        if (index == text.len or text[index] == '.') {
            if (part_count >= 4) {
                return null;
            }
            const part = text[start..index];
            if (part.len == 0 or part.len > 3) {
                return null;
            }
            if (part.len > 1 and part[0] == '0') {
                return null;
            }
            var value: u32 = 0;
            for (part) |byte| {
                if (byte < '0' or byte > '9') {
                    return null;
                }
                value = value * 10 + (byte - '0');
            }
            if (value > 255) {
                return null;
            }
            bytes[part_count] = @intCast(value);
            part_count += 1;
            start = index + 1;
        }
        index += 1;
    }
    if (part_count != 4) {
        return null;
    }
    assert(part_count == 4);
    return bytes;
}

//
// Reads a numeric IPv6 host without its zone, in the inet_pton form: eight groups of
// hexadecimal digits separated by colons, one run of zero groups written "::", and a
// dotted decimal tail allowed for the last two groups. Returns the sixteen address
// bytes in network order, or null when the text is not such an address.
//
pub fn __socket_parse_ipv6(host: []const u8) ?[16]u8 {
    assert(host.len < (1 << 32));
    var groups: [8]u16 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
    var head_count: u32 = 0;
    var tail_groups: [8]u16 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
    var tail_count: u32 = 0;
    var compressed = false;
    var index: u32 = 0;
    if (host.len >= 2 and host[0] == ':' and host[1] == ':') {
        compressed = true;
        index = 2;
        if (index == host.len) {
            return std.mem.zeroes([16]u8);
        }
    } else {
        if (host.len > 0 and host[0] == ':') {
            return null;
        }
    }
    while (index < host.len) {
        var end: u32 = index;
        while (end < host.len and host[end] != ':') {
            end += 1;
        }
        const piece = host[index..end];
        if (piece.len == 0) {
            return null;
        }
        if (std.mem.indexOfScalar(u8, piece, '.') != null) {
            if (end != host.len) {
                return null;
            }
            const tail = __socket_ipv6_tail(piece) orelse return null;
            const high: u16 = (@as(u16, tail[0]) << 8) | tail[1];
            const low: u16 = (@as(u16, tail[2]) << 8) | tail[3];
            if (compressed) {
                if (tail_count + 2 > 8) {
                    return null;
                }
                tail_groups[tail_count] = high;
                tail_groups[tail_count + 1] = low;
                tail_count += 2;
            } else {
                if (head_count + 2 > 8) {
                    return null;
                }
                groups[head_count] = high;
                groups[head_count + 1] = low;
                head_count += 2;
            }
            index = end;
            break;
        }
        const group = __socket_ipv6_group(piece) orelse return null;
        if (compressed) {
            if (tail_count >= 8) {
                return null;
            }
            tail_groups[tail_count] = group;
            tail_count += 1;
        } else {
            if (head_count >= 8) {
                return null;
            }
            groups[head_count] = group;
            head_count += 1;
        }
        index = end;
        if (index < host.len) {
            assert(host[index] == ':');
            if (index + 1 < host.len and host[index + 1] == ':') {
                if (compressed) {
                    return null;
                }
                compressed = true;
                index += 2;
                if (index == host.len) {
                    break;
                }
            } else {
                index += 1;
                if (index == host.len) {
                    return null;
                }
            }
        }
    }
    if (compressed) {
        if (head_count + tail_count >= 8) {
            return null;
        }
        var tail_index: u32 = 0;
        while (tail_index < tail_count) {
            groups[8 - tail_count + tail_index] = tail_groups[tail_index];
            tail_index += 1;
        }
    } else {
        if (head_count != 8) {
            return null;
        }
    }
    var bytes: [16]u8 = std.mem.zeroes([16]u8);
    var group_index: u32 = 0;
    while (group_index < 8) {
        bytes[group_index * 2] = @intCast(groups[group_index] >> 8);
        bytes[group_index * 2 + 1] = @intCast(groups[group_index] & 0xff);
        group_index += 1;
    }
    assert(group_index == 8);
    return bytes;
}

//
// Reads a numeric host, IPv4 or IPv6 with an optional zone after '%', and
// returns the endpoint it names with `port`, or null when the host is a name to look up
// instead. A zone that is a decimal number becomes the scope id; a zone that is an
// interface name is returned in scope_name for the operating system code to turn into a
// scope id. A zone on an IPv4 address, an empty zone and a scope id past a 32-bit field
// are refused, as getaddrinfo refuses them, by returning null with the host holding a
// ':' or a '%', which the caller reads as a numeric host that failed rather than a name.
//
pub fn __socket_parse_numeric(host: []const u8, port: u32) ?SocketNumeric {
    assert(port <= 65535);
    assert(host.len < (1 << 32));
    var address_text = host;
    var zone_text: []const u8 = "";
    if (std.mem.indexOfScalar(u8, host, '%')) |percent| {
        address_text = host[0..percent];
        zone_text = host[percent + 1 ..];
        if (zone_text.len == 0) {
            return null;
        }
    }
    var endpoint = std.mem.zeroes(SocketEndpoint);
    endpoint.port = port;
    if (std.mem.indexOfScalar(u8, address_text, ':') != null) {
        const bytes = __socket_parse_ipv6(address_text) orelse return null;
        endpoint.family = 6;
        endpoint.bytes = bytes;
    } else {
        if (zone_text.len > 0) {
            return null;
        }
        const bytes = __socket_parse_ipv4(address_text) orelse return null;
        endpoint.family = 4;
        @memcpy(endpoint.bytes[0..4], &bytes);
    }
    var scope_name: []const u8 = "";
    if (zone_text.len > 0) {
        var numeric_zone = true;
        var scope_id: u64 = 0;
        for (zone_text) |byte| {
            if (byte < '0' or byte > '9') {
                numeric_zone = false;
                break;
            }
            scope_id = scope_id * 10 + (byte - '0');
            if (scope_id > 0xffff_ffff) {
                return null;
            }
        }
        if (numeric_zone) {
            endpoint.scope_id = @intCast(scope_id);
        } else {
            scope_name = zone_text;
        }
    }
    assert(endpoint.family == 4 or endpoint.family == 6);
    return .{
        .endpoint = endpoint,
        .scope_name = scope_name,
    };
}

//
// Returns whether `host` is a host name the resolver can look up: labels of letters,
// digits, hyphens and underscores separated by dots, no label empty, starting or ending
// with a hyphen, or past 63 bytes, and the whole name past 253 bytes with one trailing
// dot allowed. A name in another script reaches here as the punycode the caller made of
// it, so a byte past ASCII is refused.
//
pub fn __socket_name_valid(host: []const u8) bool {
    var name = host;
    if (name.len > 0 and name[name.len - 1] == '.') {
        name = name[0 .. name.len - 1];
    }
    if (name.len == 0 or name.len > 253) {
        return false;
    }
    var label_start: u32 = 0;
    var index: u32 = 0;
    while (index <= name.len) {
        if (index == name.len or name[index] == '.') {
            const label = name[label_start..index];
            if (label.len == 0 or label.len > 63) {
                return false;
            }
            if (label[0] == '-' or label[label.len - 1] == '-') {
                return false;
            }
            label_start = index + 1;
        } else {
            const byte = name[index];
            const letter = (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z');
            const digit = byte >= '0' and byte <= '9';
            if (!letter and !digit and byte != '-' and byte != '_') {
                return false;
            }
        }
        index += 1;
    }
    assert(name.len >= 1);
    return true;
}

//
// Returns whether two host names name the same host: the same letters ignoring case,
// with one trailing dot on either side ignored, as host name comparison defines it.
//
pub fn __socket_name_equal(first: []const u8, second: []const u8) bool {
    var first_name = first;
    var second_name = second;
    if (first_name.len > 0 and first_name[first_name.len - 1] == '.') {
        first_name = first_name[0 .. first_name.len - 1];
    }
    if (second_name.len > 0 and second_name[second_name.len - 1] == '.') {
        second_name = second_name[0 .. second_name.len - 1];
    }
    if (first_name.len != second_name.len) {
        return false;
    }
    var index: u32 = 0;
    while (index < first_name.len) {
        var first_byte = first_name[index];
        var second_byte = second_name[index];
        if (first_byte >= 'A' and first_byte <= 'Z') {
            first_byte += 'a' - 'A';
        }
        if (second_byte >= 'A' and second_byte <= 'Z') {
            second_byte += 'a' - 'A';
        }
        if (first_byte != second_byte) {
            return false;
        }
        index += 1;
    }
    assert(index == first_name.len);
    return true;
}

//
// Checks the arguments of socket_resolve before any operating system call and returns
// zero when they can be looked up, or the negative error socket_resolve returns for
// them, in the EAI numbering its documentation gives: -2 for an empty host, -8 for a
// port past 65535, -6 for a family hint that is not 0, 4 or 6, and -22 for no room to
// write an endpoint into.
//
pub fn __socket_resolve_arguments(host: []const u8, port: u32, family_hint: u32, room: u64) i32 {
    assert(host.len < (1 << 32));
    assert(room < (1 << 32));
    if (host.len == 0) {
        return -2;
    }
    if (port > 65535) {
        return -8;
    }
    if (family_hint != 0 and family_hint != 4 and family_hint != 6) {
        return -6;
    }
    if (room == 0) {
        return -22;
    }
    return 0;
}

//
// Returns whether `endpoint` is already among the first `count` endpoints of `out`, by
// family, address, scope and path, so a lookup that finds one address twice, in
// /etc/hosts and from a name server or in two answers, reports it once. The port is not
// compared, because every endpoint of one lookup holds the same port.
//
pub fn __socket_endpoint_listed(
    out: []const SocketEndpoint,
    count: u32,
    endpoint: *const SocketEndpoint,
) bool {
    assert(count <= out.len);
    var index: u32 = 0;
    while (index < count) {
        const listed = &out[index];
        if (listed.family == endpoint.family and listed.scope_id == endpoint.scope_id and
            std.mem.eql(u8, &listed.bytes, &endpoint.bytes) and
            listed.path_length == endpoint.path_length and
            std.mem.eql(
                u8,
                listed.path[0..listed.path_length],
                endpoint.path[0..endpoint.path_length],
            ))
        {
            return true;
        }
        index += 1;
    }
    assert(index == count);
    return false;
}

//
// Adds `endpoint` to `out` at `count` when it is not already listed and `out` has room,
// and returns the new count. An endpoint past the room given is dropped, which is how a
// lookup with more answers than the caller gave room for is cut short.
//
pub fn __socket_endpoint_add(
    out: []SocketEndpoint,
    count: u32,
    endpoint: *const SocketEndpoint,
) u32 {
    assert(count <= out.len);
    if (count >= out.len) {
        return count;
    }
    if (__socket_endpoint_listed(out, count, endpoint)) {
        return count;
    }
    out[count] = endpoint.*;
    assert(count + 1 <= out.len);
    return count + 1;
}

//
// Translates the socket_poll bits wanted into the events field of a Linux and macOS
// pollfd: POLLIN, 0x0001, for reading and POLLOUT, 0x0004, for writing. The error bit
// asks for no event, because poll reports POLLERR, POLLHUP and POLLNVAL without being
// asked. Windows numbers its poll events differently and translates its own.
//
pub fn __socket_poll_events(wanted: u32) i16 {
    assert(wanted & ~socket_poll_bits_all == 0);
    var events: i16 = 0;
    if (wanted & socket_poll_read != 0) {
        events |= 0x0001;
    }
    if (wanted & socket_poll_write != 0) {
        events |= 0x0004;
    }
    assert(events & ~@as(i16, 0x0005) == 0);
    return events;
}

//
// Translates the revents field of a Linux and macOS pollfd into socket_poll bits:
// POLLIN, 0x0001, and POLLPRI, 0x0002, are readable, POLLOUT, 0x0004, is writable, and
// POLLERR, 0x0008, POLLHUP, 0x0010, and POLLNVAL, 0x0020, are the error bit, with a
// hangup also readable so the caller reads the end of the stream.
//
pub fn __socket_poll_ready(revents: i16) u32 {
    var ready: u32 = 0;
    if (revents & 0x0003 != 0) {
        ready |= socket_poll_read;
    }
    if (revents & 0x0004 != 0) {
        ready |= socket_poll_write;
    }
    if (revents & 0x0010 != 0) {
        ready |= socket_poll_read;
    }
    if (revents & 0x0038 != 0) {
        ready |= socket_poll_error;
    }
    assert(ready & ~socket_poll_bits_all == 0);
    return ready;
}

//
// The indexes of the macOS imports table. The order is fixed: the executable writers emit the
// table in this order and the runtime reads each address at its index.
//
pub const macos_index = struct {
    pub const write: u32 = 0;
    pub const mmap: u32 = 1;
    pub const munmap: u32 = 2;
    pub const mprotect: u32 = 3;
    pub const exit: u32 = 4;
    pub const clock_gettime: u32 = 5;
    pub const nanosleep: u32 = 6;
    pub const getentropy: u32 = 7;
    pub const sysconf: u32 = 8;
    pub const getcwd: u32 = 9;
    pub const getpid: u32 = 10;
    pub const getenv: u32 = 11;
    pub const gethostname: u32 = 12;
    pub const uname: u32 = 13;
    pub const sysctlbyname: u32 = 14;
    pub const getloadavg: u32 = 15;
    pub const getuid: u32 = 16;
    pub const getgid: u32 = 17;
    pub const getpwuid: u32 = 18;
    pub const getpriority: u32 = 19;
    pub const setpriority: u32 = 20;
    pub const __error: u32 = 21;
    pub const getifaddrs: u32 = 22;
    pub const freeifaddrs: u32 = 23;
    pub const mach_host_self: u32 = 24;
    pub const mach_task_self: u32 = 25;
    pub const host_statistics: u32 = 26;
    pub const host_processor_info: u32 = 27;
    pub const vm_deallocate: u32 = 28;
    pub const read: u32 = 29;
    pub const getppid: u32 = 30;
    pub const geteuid: u32 = 31;
    pub const getegid: u32 = 32;
    pub const setuid: u32 = 33;
    pub const seteuid: u32 = 34;
    pub const setgid: u32 = 35;
    pub const setegid: u32 = 36;
    pub const chdir: u32 = 37;
    pub const umask: u32 = 38;
    pub const kill: u32 = 39;
    pub const getrusage: u32 = 40;
    pub const isatty: u32 = 41;
    pub const setenv: u32 = 42;
    pub const unsetenv: u32 = 43;
    pub const _NSGetExecutablePath: u32 = 44;
    pub const _NSGetEnviron: u32 = 45;
    pub const realpath: u32 = 46;
    pub const sigaction: u32 = 47;
    pub const open: u32 = 48;
    pub const close: u32 = 49;
    pub const pread: u32 = 50;
    pub const pwrite: u32 = 51;
    pub const stat_inode64: u32 = 52;
    pub const lstat_inode64: u32 = 53;
    pub const fstat_inode64: u32 = 54;
    pub const access: u32 = 55;
    pub const mkdir: u32 = 56;
    pub const rmdir: u32 = 57;
    pub const unlink: u32 = 58;
    pub const rename: u32 = 59;
    pub const link: u32 = 60;
    pub const symlink: u32 = 61;
    pub const readlink: u32 = 62;
    pub const chmod: u32 = 63;
    pub const fchmod: u32 = 64;
    pub const fchmodat: u32 = 65;
    pub const chown: u32 = 66;
    pub const fchown: u32 = 67;
    pub const lchown: u32 = 68;
    pub const truncate: u32 = 69;
    pub const ftruncate: u32 = 70;
    pub const utimensat: u32 = 71;
    pub const futimens: u32 = 72;
    pub const fsync: u32 = 73;
    pub const fdatasync: u32 = 74;
    pub const fdopendir_inode64: u32 = 75;
    pub const readdir_inode64: u32 = 76;
    pub const closedir: u32 = 77;
    pub const statfs_inode64: u32 = 78;
    //
    // The unsuffixed forms of the six functions above that have $INODE64 forms. arm64
    // libSystem exports only these, and they fill the 64-bit inode structs there; x86_64
    // exports them too, but they fill the older structs, so the runtime calls them only
    // on aarch64. Every executable imports both forms, each as a weak import.
    //
    pub const stat_aarch64: u32 = 79;
    pub const lstat_aarch64: u32 = 80;
    pub const fstat_aarch64: u32 = 81;
    pub const fdopendir_aarch64: u32 = 82;
    pub const readdir_aarch64: u32 = 83;
    pub const statfs_aarch64: u32 = 84;
    pub const ioctl: u32 = 85;
    pub const tcgetattr: u32 = 86;
    pub const tcsetattr: u32 = 87;
    pub const socket: u32 = 88;
    pub const sendto: u32 = 89;
    pub const recvfrom: u32 = 90;
    pub const poll: u32 = 91;
    pub const fork: u32 = 92;
    pub const execve: u32 = 93;
    pub const pipe: u32 = 94;
    pub const dup2: u32 = 95;
    pub const fcntl: u32 = 96;
    pub const setsid: u32 = 97;
    pub const waitpid: u32 = 98;
    pub const _exit: u32 = 99;
    pub const socketpair: u32 = 100;
    pub const sigprocmask: u32 = 101;
    pub const bind: u32 = 102;
    pub const listen: u32 = 103;
    pub const accept: u32 = 104;
    pub const connect: u32 = 105;
    pub const setsockopt: u32 = 106;
    pub const getsockopt: u32 = 107;
    pub const shutdown: u32 = 108;
    pub const recv: u32 = 109;
    pub const send: u32 = 110;
    pub const getsockname: u32 = 111;
    pub const getpeername: u32 = 112;
    pub const getaddrinfo: u32 = 113;
    pub const freeaddrinfo: u32 = 114;
    pub const if_nametoindex: u32 = 115;
    pub const getgroups: u32 = 116;
    pub const setgroups: u32 = 117;
    pub const initgroups: u32 = 118;
    pub const getpwnam: u32 = 119;
    pub const getgrnam: u32 = 120;
    pub const getrlimit: u32 = 121;
    pub const select: u32 = 122;
};

//
// The functions of the macOS imports table, in table order.
//
pub const macos_imports = [_]ImportedFunction{
    .{
        .library = libsystem_path,
        .name = "write",
    },
    .{
        .library = libsystem_path,
        .name = "mmap",
    },
    .{
        .library = libsystem_path,
        .name = "munmap",
    },
    .{
        .library = libsystem_path,
        .name = "mprotect",
    },
    .{
        .library = libsystem_path,
        .name = "exit",
    },
    .{
        .library = libsystem_path,
        .name = "clock_gettime",
    },
    .{
        .library = libsystem_path,
        .name = "nanosleep",
    },
    .{
        .library = libsystem_path,
        .name = "getentropy",
    },
    .{
        .library = libsystem_path,
        .name = "sysconf",
    },
    .{
        .library = libsystem_path,
        .name = "getcwd",
    },
    .{
        .library = libsystem_path,
        .name = "getpid",
    },    .{
        .library = libsystem_path,
        .name = "getenv",
    },
    .{
        .library = libsystem_path,
        .name = "gethostname",
    },
    .{
        .library = libsystem_path,
        .name = "uname",
    },
    .{
        .library = libsystem_path,
        .name = "sysctlbyname",
    },
    .{
        .library = libsystem_path,
        .name = "getloadavg",
    },
    .{
        .library = libsystem_path,
        .name = "getuid",
    },
    .{
        .library = libsystem_path,
        .name = "getgid",
    },
    .{
        .library = libsystem_path,
        .name = "getpwuid",
    },
    .{
        .library = libsystem_path,
        .name = "getpriority",
    },
    .{
        .library = libsystem_path,
        .name = "setpriority",
    },
    .{
        .library = libsystem_path,
        .name = "__error",
    },
    .{
        .library = libsystem_path,
        .name = "getifaddrs",
    },
    .{
        .library = libsystem_path,
        .name = "freeifaddrs",
    },
    .{
        .library = libsystem_path,
        .name = "mach_host_self",
    },
    .{
        .library = libsystem_path,
        .name = "mach_task_self",
    },
    .{
        .library = libsystem_path,
        .name = "host_statistics",
    },
    .{
        .library = libsystem_path,
        .name = "host_processor_info",
    },
    .{
        .library = libsystem_path,
        .name = "vm_deallocate",
    },
    .{
        .library = libsystem_path,
        .name = "read",
    },
    .{
        .library = libsystem_path,
        .name = "getppid",
    },
    .{
        .library = libsystem_path,
        .name = "geteuid",
    },
    .{
        .library = libsystem_path,
        .name = "getegid",
    },
    .{
        .library = libsystem_path,
        .name = "setuid",
    },
    .{
        .library = libsystem_path,
        .name = "seteuid",
    },
    .{
        .library = libsystem_path,
        .name = "setgid",
    },
    .{
        .library = libsystem_path,
        .name = "setegid",
    },
    .{
        .library = libsystem_path,
        .name = "chdir",
    },
    .{
        .library = libsystem_path,
        .name = "umask",
    },
    .{
        .library = libsystem_path,
        .name = "kill",
    },
    .{
        .library = libsystem_path,
        .name = "getrusage",
    },
    .{
        .library = libsystem_path,
        .name = "isatty",
    },
    .{
        .library = libsystem_path,
        .name = "setenv",
    },
    .{
        .library = libsystem_path,
        .name = "unsetenv",
    },
    .{
        .library = libsystem_path,
        .name = "_NSGetExecutablePath",
    },
    .{
        .library = libsystem_path,
        .name = "_NSGetEnviron",
    },
    .{
        .library = libsystem_path,
        .name = "realpath",
    },
    .{
        .library = libsystem_path,
        .name = "sigaction",
    },
    .{
        .library = libsystem_path,
        .name = "open",
    },
    .{
        .library = libsystem_path,
        .name = "close",
    },
    .{
        .library = libsystem_path,
        .name = "pread",
    },
    .{
        .library = libsystem_path,
        .name = "pwrite",
    },
    .{
        .library = libsystem_path,
        .name = "stat$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "lstat$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "fstat$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "access",
    },
    .{
        .library = libsystem_path,
        .name = "mkdir",
    },
    .{
        .library = libsystem_path,
        .name = "rmdir",
    },
    .{
        .library = libsystem_path,
        .name = "unlink",
    },
    .{
        .library = libsystem_path,
        .name = "rename",
    },
    .{
        .library = libsystem_path,
        .name = "link",
    },
    .{
        .library = libsystem_path,
        .name = "symlink",
    },
    .{
        .library = libsystem_path,
        .name = "readlink",
    },
    .{
        .library = libsystem_path,
        .name = "chmod",
    },
    .{
        .library = libsystem_path,
        .name = "fchmod",
    },
    .{
        .library = libsystem_path,
        .name = "fchmodat",
    },
    .{
        .library = libsystem_path,
        .name = "chown",
    },
    .{
        .library = libsystem_path,
        .name = "fchown",
    },
    .{
        .library = libsystem_path,
        .name = "lchown",
    },
    .{
        .library = libsystem_path,
        .name = "truncate",
    },
    .{
        .library = libsystem_path,
        .name = "ftruncate",
    },
    .{
        .library = libsystem_path,
        .name = "utimensat",
    },
    .{
        .library = libsystem_path,
        .name = "futimens",
    },
    .{
        .library = libsystem_path,
        .name = "fsync",
    },
    .{
        .library = libsystem_path,
        .name = "fdatasync",
    },
    .{
        .library = libsystem_path,
        .name = "fdopendir$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "readdir$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "closedir",
    },
    .{
        .library = libsystem_path,
        .name = "statfs$INODE64",
    },    .{
        .library = libsystem_path,
        .name = "stat",
    },
    .{
        .library = libsystem_path,
        .name = "lstat",
    },
    .{
        .library = libsystem_path,
        .name = "fstat",
    },
    .{
        .library = libsystem_path,
        .name = "fdopendir",
    },
    .{
        .library = libsystem_path,
        .name = "readdir",
    },
    .{
        .library = libsystem_path,
        .name = "statfs",
    },
    .{
        .library = libsystem_path,
        .name = "ioctl",
    },
    .{
        .library = libsystem_path,
        .name = "tcgetattr",
    },
    .{
        .library = libsystem_path,
        .name = "tcsetattr",
    },
    .{
        .library = libsystem_path,
        .name = "socket",
    },
    .{
        .library = libsystem_path,
        .name = "sendto",
    },
    .{
        .library = libsystem_path,
        .name = "recvfrom",
    },
    .{
        .library = libsystem_path,
        .name = "poll",
    },
    .{
        .library = libsystem_path,
        .name = "fork",
    },
    .{
        .library = libsystem_path,
        .name = "execve",
    },
    .{
        .library = libsystem_path,
        .name = "pipe",
    },
    .{
        .library = libsystem_path,
        .name = "dup2",
    },
    .{
        .library = libsystem_path,
        .name = "fcntl",
    },
    .{
        .library = libsystem_path,
        .name = "setsid",
    },
    .{
        .library = libsystem_path,
        .name = "waitpid",
    },
    .{
        .library = libsystem_path,
        .name = "_exit",
    },
    .{
        .library = libsystem_path,
        .name = "socketpair",
    },
    .{
        .library = libsystem_path,
        .name = "sigprocmask",
    },
    .{
        .library = libsystem_path,
        .name = "bind",
    },
    .{
        .library = libsystem_path,
        .name = "listen",
    },
    .{
        .library = libsystem_path,
        .name = "accept",
    },
    .{
        .library = libsystem_path,
        .name = "connect",
    },
    .{
        .library = libsystem_path,
        .name = "setsockopt",
    },
    .{
        .library = libsystem_path,
        .name = "getsockopt",
    },
    .{
        .library = libsystem_path,
        .name = "shutdown",
    },
    .{
        .library = libsystem_path,
        .name = "recv",
    },
    .{
        .library = libsystem_path,
        .name = "send",
    },
    .{
        .library = libsystem_path,
        .name = "getsockname",
    },
    .{
        .library = libsystem_path,
        .name = "getpeername",
    },
    .{
        .library = libsystem_path,
        .name = "getaddrinfo",
    },
    .{
        .library = libsystem_path,
        .name = "freeaddrinfo",
    },
    .{
        .library = libsystem_path,
        .name = "if_nametoindex",
    },
    .{
        .library = libsystem_path,
        .name = "getgroups",
    },
    .{
        .library = libsystem_path,
        .name = "setgroups",
    },
    .{
        .library = libsystem_path,
        .name = "initgroups",
    },
    .{
        .library = libsystem_path,
        .name = "getpwnam",
    },
    .{
        .library = libsystem_path,
        .name = "getgrnam",
    },
    .{
        .library = libsystem_path,
        .name = "getrlimit",
    },
    .{
        .library = libsystem_path,
        .name = "select",
    },
};

//
// The indexes of the Windows imports table. The order is fixed: the executable writers emit the
// import address table in this order and the runtime reads each address at its index.
//
pub const windows_index = struct {
    pub const GetStdHandle: u32 = 0;
    pub const WriteFile: u32 = 1;
    pub const VirtualAlloc: u32 = 2;
    pub const VirtualFree: u32 = 3;
    pub const VirtualProtect: u32 = 4;
    pub const ExitProcess: u32 = 5;
    pub const QueryPerformanceCounter: u32 = 6;
    pub const QueryPerformanceFrequency: u32 = 7;
    pub const GetSystemTimePreciseAsFileTime: u32 = 8;
    pub const Sleep: u32 = 9;
    pub const GetDynamicTimeZoneInformation: u32 = 10;
    pub const GetUserGeoID: u32 = 11;
    pub const GetCurrentDirectoryW: u32 = 12;
    pub const GetCurrentProcessId: u32 = 13;
    pub const ProcessPrng: u32 = 14;
    pub const GetEnvironmentVariableW: u32 = 15;
    pub const GetComputerNameExW: u32 = 16;
    pub const GlobalMemoryStatusEx: u32 = 17;
    pub const GetTickCount64: u32 = 18;
    pub const GetSystemInfo: u32 = 19;
    pub const GetActiveProcessorCount: u32 = 20;
    pub const OpenProcess: u32 = 21;
    pub const CloseHandle: u32 = 22;
    pub const GetCurrentProcess: u32 = 23;
    pub const GetPriorityClass: u32 = 24;
    pub const SetPriorityClass: u32 = 25;
    pub const GetLastError: u32 = 26;
    pub const GetCommandLineW: u32 = 27;
    pub const GetEnvironmentStringsW: u32 = 28;
    pub const FreeEnvironmentStringsW: u32 = 29;
    pub const GetModuleFileNameW: u32 = 30;
    pub const SetEnvironmentVariableW: u32 = 31;
    pub const SetCurrentDirectoryW: u32 = 32;
    pub const TerminateProcess: u32 = 33;
    pub const GetProcessTimes: u32 = 34;
    pub const K32GetProcessMemoryInfo: u32 = 35;
    pub const ReadFile: u32 = 36;
    pub const GetConsoleMode: u32 = 37;
    pub const SetConsoleCtrlHandler: u32 = 38;
    pub const GetExitCodeProcess: u32 = 39;
    pub const GetUserNameW: u32 = 40;
    pub const RegGetValueW: u32 = 41;
    pub const RtlGetVersion: u32 = 42;
    pub const NtQuerySystemInformation: u32 = 43;
    pub const NtQueryInformationProcess: u32 = 44;
    pub const GetAdaptersAddresses: u32 = 45;
    pub const CreateFileW: u32 = 46;
    pub const GetFileInformationByHandle: u32 = 47;
    pub const GetFileInformationByHandleEx: u32 = 48;
    pub const GetFileAttributesW: u32 = 49;
    pub const CreateDirectoryW: u32 = 50;
    pub const RemoveDirectoryW: u32 = 51;
    pub const DeleteFileW: u32 = 52;
    pub const MoveFileExW: u32 = 53;
    pub const CreateHardLinkW: u32 = 54;
    pub const CreateSymbolicLinkW: u32 = 55;
    pub const GetFinalPathNameByHandleW: u32 = 56;
    pub const SetFileAttributesW: u32 = 57;
    pub const SetFileTime: u32 = 58;
    pub const FlushFileBuffers: u32 = 59;
    pub const FindFirstFileW: u32 = 60;
    pub const FindNextFileW: u32 = 61;
    pub const FindClose: u32 = 62;
    pub const GetDiskFreeSpaceExW: u32 = 63;
    pub const GetDiskFreeSpaceW: u32 = 64;
    pub const GetFileType: u32 = 65;
    pub const DeviceIoControl: u32 = 66;
    pub const SetFileInformationByHandle: u32 = 67;
    pub const GetConsoleScreenBufferInfo: u32 = 68;
    pub const SetConsoleMode: u32 = 69;
    pub const WSAStartup: u32 = 70;
    pub const socket: u32 = 71;
    pub const sendto: u32 = 72;
    pub const recvfrom: u32 = 73;
    pub const closesocket: u32 = 74;
    pub const select: u32 = 75;
    pub const WSAGetLastError: u32 = 76;
    pub const CreateProcessW: u32 = 77;
    pub const CreatePipe: u32 = 78;
    pub const SetHandleInformation: u32 = 79;
    pub const WaitForSingleObject: u32 = 80;
    pub const DuplicateHandle: u32 = 81;
    pub const SetNamedPipeHandleState: u32 = 82;
    pub const CreateThread: u32 = 83;
    pub const CancelSynchronousIo: u32 = 84;
    pub const WSASocketW: u32 = 85;
    pub const bind: u32 = 86;
    pub const listen: u32 = 87;
    pub const accept: u32 = 88;
    pub const connect: u32 = 89;
    pub const setsockopt: u32 = 90;
    pub const getsockopt: u32 = 91;
    pub const shutdown: u32 = 92;
    pub const recv: u32 = 93;
    pub const send: u32 = 94;
    pub const getsockname: u32 = 95;
    pub const getpeername: u32 = 96;
    pub const WSAPoll: u32 = 97;
    pub const ioctlsocket: u32 = 98;
    pub const WSAIoctl: u32 = 99;
    pub const GetAddrInfoW: u32 = 100;
    pub const FreeAddrInfoW: u32 = 101;
    pub const GetNameInfoW: u32 = 102;
    pub const if_nametoindex: u32 = 103;
    pub const CreateNamedPipeW: u32 = 104;
    pub const GetStartupInfoW: u32 = 105;
    pub const GetGeoInfoW: u32 = 106;
    pub const RegOpenKeyExW: u32 = 107;
    pub const RegQueryInfoKeyW: u32 = 108;
    pub const RegEnumKeyExW: u32 = 109;
    pub const RegQueryValueExW: u32 = 110;
    pub const RegCloseKey: u32 = 111;
};

//
// The functions of the Windows imports table, in table order. ProcessPrng is the random source
// Windows 10 and later document for user-mode programs.
//
pub const windows_imports = [_]ImportedFunction{
    .{
        .library = "kernel32.dll",
        .name = "GetStdHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "WriteFile",
    },
    .{
        .library = "kernel32.dll",
        .name = "VirtualAlloc",
    },
    .{
        .library = "kernel32.dll",
        .name = "VirtualFree",
    },
    .{
        .library = "kernel32.dll",
        .name = "VirtualProtect",
    },
    .{
        .library = "kernel32.dll",
        .name = "ExitProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "QueryPerformanceCounter",
    },
    .{
        .library = "kernel32.dll",
        .name = "QueryPerformanceFrequency",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetSystemTimePreciseAsFileTime",
    },
    .{
        .library = "kernel32.dll",
        .name = "Sleep",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetDynamicTimeZoneInformation",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetUserGeoID",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentProcessId",
    },
    .{
        .library = "bcryptprimitives.dll",
        .name = "ProcessPrng",
    },    .{
        .library = "kernel32.dll",
        .name = "GetEnvironmentVariableW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetComputerNameExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GlobalMemoryStatusEx",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetTickCount64",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetSystemInfo",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetActiveProcessorCount",
    },
    .{
        .library = "kernel32.dll",
        .name = "OpenProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "CloseHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetPriorityClass",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetPriorityClass",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetLastError",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCommandLineW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetEnvironmentStringsW",
    },
    .{
        .library = "kernel32.dll",
        .name = "FreeEnvironmentStringsW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetModuleFileNameW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetEnvironmentVariableW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetCurrentDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "TerminateProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetProcessTimes",
    },
    .{
        .library = "kernel32.dll",
        .name = "K32GetProcessMemoryInfo",
    },
    .{
        .library = "kernel32.dll",
        .name = "ReadFile",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetConsoleMode",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetConsoleCtrlHandler",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetExitCodeProcess",
    },
    .{
        .library = "advapi32.dll",
        .name = "GetUserNameW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegGetValueW",
    },
    .{
        .library = "ntdll.dll",
        .name = "RtlGetVersion",
    },
    .{
        .library = "ntdll.dll",
        .name = "NtQuerySystemInformation",
    },
    .{
        .library = "ntdll.dll",
        .name = "NtQueryInformationProcess",
    },
    .{
        .library = "iphlpapi.dll",
        .name = "GetAdaptersAddresses",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileInformationByHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileInformationByHandleEx",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileAttributesW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "RemoveDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "DeleteFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "MoveFileExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateHardLinkW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateSymbolicLinkW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFinalPathNameByHandleW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetFileAttributesW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetFileTime",
    },
    .{
        .library = "kernel32.dll",
        .name = "FlushFileBuffers",
    },
    .{
        .library = "kernel32.dll",
        .name = "FindFirstFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "FindNextFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "FindClose",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetDiskFreeSpaceExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetDiskFreeSpaceW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileType",
    },
    .{
        .library = "kernel32.dll",
        .name = "DeviceIoControl",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetFileInformationByHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetConsoleScreenBufferInfo",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetConsoleMode",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAStartup",
    },
    .{
        .library = "ws2_32.dll",
        .name = "socket",
    },
    .{
        .library = "ws2_32.dll",
        .name = "sendto",
    },
    .{
        .library = "ws2_32.dll",
        .name = "recvfrom",
    },
    .{
        .library = "ws2_32.dll",
        .name = "closesocket",
    },
    .{
        .library = "ws2_32.dll",
        .name = "select",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAGetLastError",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateProcessW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreatePipe",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetHandleInformation",
    },
    .{
        .library = "kernel32.dll",
        .name = "WaitForSingleObject",
    },
    .{
        .library = "kernel32.dll",
        .name = "DuplicateHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetNamedPipeHandleState",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateThread",
    },
    .{
        .library = "kernel32.dll",
        .name = "CancelSynchronousIo",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSASocketW",
    },
    .{
        .library = "ws2_32.dll",
        .name = "bind",
    },
    .{
        .library = "ws2_32.dll",
        .name = "listen",
    },
    .{
        .library = "ws2_32.dll",
        .name = "accept",
    },
    .{
        .library = "ws2_32.dll",
        .name = "connect",
    },
    .{
        .library = "ws2_32.dll",
        .name = "setsockopt",
    },
    .{
        .library = "ws2_32.dll",
        .name = "getsockopt",
    },
    .{
        .library = "ws2_32.dll",
        .name = "shutdown",
    },
    .{
        .library = "ws2_32.dll",
        .name = "recv",
    },
    .{
        .library = "ws2_32.dll",
        .name = "send",
    },
    .{
        .library = "ws2_32.dll",
        .name = "getsockname",
    },
    .{
        .library = "ws2_32.dll",
        .name = "getpeername",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAPoll",
    },
    .{
        .library = "ws2_32.dll",
        .name = "ioctlsocket",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAIoctl",
    },
    .{
        .library = "ws2_32.dll",
        .name = "GetAddrInfoW",
    },
    .{
        .library = "ws2_32.dll",
        .name = "FreeAddrInfoW",
    },
    .{
        .library = "ws2_32.dll",
        .name = "GetNameInfoW",
    },
    .{
        .library = "iphlpapi.dll",
        .name = "if_nametoindex",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateNamedPipeW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetStartupInfoW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetGeoInfoW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegOpenKeyExW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegQueryInfoKeyW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegEnumKeyExW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegQueryValueExW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegCloseKey",
    },
};

comptime {
    assert(macos_imports.len == macos_index.select + 1);
    assert(windows_imports.len == windows_index.RegCloseKey + 1);
}

//
// The size every mapping is rounded up to and aligned on: Windows reserves address space in 64 KiB
// granules, and 64 KiB is a multiple of every page size Linux and macOS use, so one size works on
// every platform.
//
pub const mapping_granularity: u64 = 64 * 1024;

//
// The operating system state the runtime keeps: which system it is and how to reach it.
//
pub const Platform = struct {
    //
    // The operating system.
    //
    os: Os,

    //
    // The imports table on macOS and Windows; unused on Linux.
    //
    imports: [*]const u64,

    //
    // Where standard input comes from: file descriptor 0, or the Windows handle GetStdHandle
    // returned.
    //
    standard_input: u64,

    //
    // Where standard output goes: file descriptor 1, or the Windows handle GetStdHandle returned.
    //
    standard_output: u64,

    //
    // Where standard error goes: file descriptor 2, or the Windows handle.
    //
    standard_error: u64,

    //
    // The address of the argument table the program started with, an array of addresses of
    // zero-terminated strings ended by a zero address, on Linux and macOS. Zero on Windows,
    // where the command line is read through the imports, and zero in a test platform that
    // was not started by the startup stub.
    //
    arguments: u64,

    //
    // The address of the environment table the program started with, in the same form as
    // arguments, on Linux and macOS. Zero on Windows and in a test platform. On macOS the
    // live environment is read through _NSGetEnviron instead, because setenv can move the
    // table; on Linux this table is the starting environment the overlay in
    // platform-linux.zig is read over.
    //
    environment: u64,

    //
    // A fixed reading of the monotonic clock, for the event loop's unit tests, which move the
    // clock by hand to test timers deterministically; 0, the default, reads the operating
    // system's clock. Nothing outside the tests sets it.
    //
    test_monotonic_nanoseconds: u64 = 0,

    //
    // Makes socket_open refuse an IPv6 socket, for the unit tests of what a server does on a
    // machine without IPv6, which the test machines have. Nothing outside the tests sets it.
    //
    test_without_ipv6: bool = false,
};

//
// Fills `platform` for the operating system the startup code named, fetching the Windows
// standard handles once so every later write is one call.
//
pub fn init_platform(platform: *Platform, os: Os, imports: [*]const u64) void {
    platform.* = .{
        .os = os,
        .imports = imports,
        .standard_input = 0,
        .standard_output = 1,
        .standard_error = 2,
        .arguments = 0,
        .environment = 0,
    };
    if (os == .windows) {
        platform.standard_input = platform_windows.standard_handle(imports, .standard_input);
        platform.standard_output = platform_windows.standard_handle(imports, .standard_output);
        platform.standard_error = platform_windows.standard_handle(imports, .standard_error);
    }
    assert(platform.os == os);
}

//
// Fills `platform` as init_platform does and records where the program's arguments and
// environment are, from the fifth and sixth arguments the startup stub passes to
// jsn_runtime_start. On Linux `arguments_or_stack` is the initial stack address, with the
// argument count first, then the argument table, a zero address and the environment table,
// and `environment` is zero; the two tables are derived from the stack. On macOS the two are
// the argument and environment tables dyld passed. On Windows both are zero and the command
// line and environment are read through the imports when they are asked for.
//
pub fn init_platform_start(
    platform: *Platform,
    os: Os,
    imports: [*]const u64,
    arguments_or_stack: u64,
    environment: u64,
) void {
    init_platform(platform, os, imports);
    switch (os) {
        .linux => {
            if (arguments_or_stack != 0) {
                const pointers = platform_linux.initial_stack_pointers(arguments_or_stack);
                platform.arguments = pointers.arguments;
                platform.environment = pointers.environment;
            }
            assert(environment == 0);
        },
        .macos => {
            platform.arguments = arguments_or_stack;
            platform.environment = environment;
        },
        .windows => {
            assert(arguments_or_stack == 0);
            assert(environment == 0);
        },
    }
    assert(platform.os == os);
}

//
// Writes `bytes` to a stream with one call. Returns whether every byte was written, so a failed
// or short write is reported the same way.
//
pub fn write_bytes(platform: *const Platform, stream: Stream, bytes: []const u8) bool {
    return write_bytes_code(platform, stream, bytes) == 0;
}

//
// Writes `bytes` to standard output or standard error, as write_bytes does. Returns zero, or
// libuv's negative error code for the write that failed, such as -32 for EPIPE on Linux.
//
pub fn write_bytes_code(platform: *const Platform, stream: Stream, bytes: []const u8) i32 {
    assert(stream != .standard_input);
    assert(bytes.len < (1 << 32));
    var handle = platform.standard_output;
    if (stream == .standard_error) {
        handle = platform.standard_error;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.write(@intCast(handle), bytes);
        },
        .macos => {
            return platform_macos.write(platform.imports, @intCast(handle), bytes);
        },
        .windows => {
            return platform_windows.write(platform.imports, handle, bytes);
        },
    }
}

//
// Maps `length` bytes of zeroed, readable and writable memory, a multiple of
// mapping_granularity. Returns null when the system has no memory left.
//
pub fn map_pages(platform: *const Platform, length: u64) ?[*]u8 {
    assert(length > 0);
    assert(length % mapping_granularity == 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.map(length);
        },
        .macos => {
            return platform_macos.map(platform.imports, length);
        },
        .windows => {
            return platform_windows.map(platform.imports, length);
        },
    }
}

//
// Gives back a whole mapping that map_pages returned, with the same address and length.
//
pub fn unmap_pages(platform: *const Platform, memory: [*]u8, length: u64) void {
    assert(length % mapping_granularity == 0);
    assert(@intFromPtr(memory) % std.heap.page_size_min == 0);
    switch (platform.os) {
        .linux => {
            platform_linux.unmap(memory, length);
        },
        .macos => {
            platform_macos.unmap(platform.imports, memory, length);
        },
        .windows => {
            platform_windows.unmap(platform.imports, memory);
        },
    }
}

//
// Makes `length` bytes at `memory`, inside a mapping, inaccessible, so a coroutine stack that
// overflows into its guard faults instead of writing over other memory. Returns whether the
// system did it.
//
pub fn protect_pages_none(platform: *const Platform, memory: [*]u8, length: u64) bool {
    assert(length % mapping_granularity == 0);
    assert(@intFromPtr(memory) % std.heap.page_size_min == 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.protect_none(memory, length);
        },
        .macos => {
            return platform_macos.protect_none(platform.imports, memory, length);
        },
        .windows => {
            return platform_windows.protect_none(platform.imports, memory, length);
        },
    }
}

//
// Ends the process with an exit code.
//
pub fn exit_process(platform: *const Platform, code: u8) noreturn {
    switch (platform.os) {
        .linux => {
            platform_linux.exit(code);
        },
        .macos => {
            platform_macos.exit(platform.imports, code);
        },
        .windows => {
            platform_windows.exit(platform.imports, code);
        },
    }
}

//
// Returns nanoseconds of a clock that never goes backwards, for performance.now and timers.
//
pub fn monotonic_nanoseconds(platform: *const Platform) u64 {
    if (platform.test_monotonic_nanoseconds != 0) {
        return platform.test_monotonic_nanoseconds;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.clock_nanoseconds(platform_linux.clock_monotonic);
        },
        .macos => {
            return platform_macos.clock_nanoseconds(platform.imports, platform_macos.clock_monotonic);
        },
        .windows => {
            return platform_windows.monotonic_nanoseconds(platform.imports);
        },
    }
}

//
// Returns nanoseconds since 1970-01-01T00:00:00Z of the wall clock, for Date.now.
//
pub fn wall_clock_nanoseconds(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.clock_nanoseconds(platform_linux.clock_realtime);
        },
        .macos => {
            return platform_macos.clock_nanoseconds(platform.imports, platform_macos.clock_realtime);
        },
        .windows => {
            return platform_windows.wall_clock_nanoseconds(platform.imports);
        },
    }
}

//
// The machine's time zone as Windows has it, for the machine's local time. Windows only: Linux
// and macOS name the zone in TZ and files.
//
pub fn machine_time_zone(platform: *const Platform, buffer: []u8) platform_windows.MachineTimeZone {
    assert(platform.os == .windows);
    return platform_windows.machine_time_zone(platform.imports, buffer);
}

//
// The two-letter code of the user's nation in Windows' settings, or null. Windows only.
//
pub fn user_region(platform: *const Platform) ?[2]u8 {
    assert(platform.os == .windows);
    return platform_windows.user_region(platform.imports);
}

//
// Sleeps for at least `nanoseconds`, so the event loop waits for its next timer without spinning.
//
pub fn sleep_nanoseconds(platform: *const Platform, nanoseconds: u64) void {
    switch (platform.os) {
        .linux => {
            platform_linux.sleep(nanoseconds);
        },
        .macos => {
            platform_macos.sleep(platform.imports, nanoseconds);
        },
        .windows => {
            platform_windows.sleep(platform.imports, nanoseconds);
        },
    }
}

//
// Fills `buffer` with random bytes from the system, to seed Math.random and make symbols' hash
// codes unpredictable.
//
pub fn fill_random(platform: *const Platform, buffer: []u8) void {
    assert(buffer.len <= 256);
    switch (platform.os) {
        .linux => {
            platform_linux.fill_random(buffer);
        },
        .macos => {
            platform_macos.fill_random(platform.imports, buffer);
        },
        .windows => {
            platform_windows.fill_random(platform.imports, buffer);
        },
    }
}

//
// Writes the absolute path of the program's current directory into `buffer`, as WTF-8, and
// returns it, or returns null when it does not fit or cannot be read, for process.cwd and
// path.resolve.
//
pub fn current_directory(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.current_directory(buffer);
        },
        .macos => {
            return platform_macos.current_directory(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.current_directory(platform.imports, buffer);
        },
    }
}

//
// Returns the id the operating system gave the program's process, for process.pid and the
// "(node:<pid>)" in front of node's warnings.
//
pub fn process_id(platform: *const Platform) u32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.process_id();
        },
        .macos => {
            return platform_macos.process_id(platform.imports);
        },
        .windows => {
            return platform_windows.process_id(platform.imports);
        },
    }
}

//
// Clears `entry` to empty strings, an IPv4 family and no scope, ready for the platform code
// to fill. AddressFamily has no zero tag, so std.mem.zeroes cannot make one of these.
//
pub fn clear_network_address(entry: *NetworkAddress) void {
    entry.* = .{
        .interface_name = std.mem.zeroes([64]u8),
        .interface_name_length = 0,
        .address = std.mem.zeroes([64]u8),
        .address_length = 0,
        .netmask = std.mem.zeroes([64]u8),
        .netmask_length = 0,
        .mac = std.mem.zeroes([18]u8),
        .family = .ipv4,
        .internal = false,
        .scope_id = 0,
    };
    assert(entry.address_length == 0);
    assert(entry.scope_id == 0);
}

//
// Copies `source` into `destination`, cut short when it does not fit, zeroes the rest of
// `destination` so no earlier bytes leak through the unused part, and returns how many bytes
// were copied. The platform code fills the fixed arrays of CpuInfo, UserInfo and
// NetworkAddress with it.
//
pub fn store_string(destination: []u8, source: []const u8) u32 {
    assert(destination.len > 0);
    assert(destination.len < (1 << 32));
    @memset(destination, 0);
    var length = source.len;
    if (length > destination.len) {
        length = destination.len;
    }
    @memcpy(destination[0..length], source[0..length]);
    assert(length <= destination.len);
    return @intCast(length);
}

//
// Writes the dotted decimal text of an IPv4 address into `buffer`, which must hold 15 bytes,
// and returns it, for os.networkInterfaces on every platform.
//
pub fn format_ipv4(address: *const [4]u8, buffer: []u8) []u8 {
    assert(buffer.len >= 15);
    var written: u32 = 0;
    for (address, 0..) |byte, index| {
        if (index > 0) {
            buffer[written] = '.';
            written += 1;
        }
        written += write_decimal(buffer[written..], byte);
    }
    assert(written >= 7);
    assert(written <= 15);
    return buffer[0..written];
}

//
// Writes the colon hexadecimal text of an IPv6 address into `buffer`, which must hold 45
// bytes, and returns it. The longest run of two or more zero groups becomes "::", the first
// such run when two tie, as inet_ntop writes it, so the text matches node's.
//
pub fn format_ipv6(address: *const [16]u8, buffer: []u8) []u8 {
    assert(buffer.len >= 45);
    var groups: [8]u16 = undefined;
    for (0..8) |index| {
        const high: u16 = address[index * 2];
        const low: u16 = address[index * 2 + 1];
        groups[index] = (high << 8) | low;
    }
    var best_start: u32 = 8;
    var best_length: u32 = 0;
    var run_start: u32 = 8;
    var run_length: u32 = 0;
    for (groups, 0..) |group, index| {
        if (group == 0) {
            if (run_length == 0) {
                run_start = @intCast(index);
            }
            run_length += 1;
            if (run_length > best_length) {
                best_start = run_start;
                best_length = run_length;
            }
        } else {
            run_length = 0;
        }
    }
    if (best_length < 2) {
        best_start = 8;
        best_length = 0;
    }
    var written: u32 = 0;
    var index: u32 = 0;
    while (index < 8) {
        if (index == best_start) {
            buffer[written] = ':';
            buffer[written + 1] = ':';
            written += 2;
            index += best_length;
            if (index >= 8) {
                break;
            }
        } else {
            if (written > 0) {
                if (buffer[written - 1] != ':') {
                    buffer[written] = ':';
                    written += 1;
                }
            }
            written += write_hexadecimal(buffer[written..], groups[index]);
            index += 1;
        }
    }
    assert(written >= 2);
    assert(written <= 45);
    return buffer[0..written];
}

//
// Writes the "aa:bb:cc:dd:ee:ff" text of a mac address into `buffer`, which must hold 17
// bytes, and returns it, for os.networkInterfaces on every platform.
//
pub fn format_mac(address: *const [6]u8, buffer: []u8) []u8 {
    assert(buffer.len >= 17);
    const digits = "0123456789abcdef";
    var written: u32 = 0;
    for (address, 0..) |byte, index| {
        if (index > 0) {
            buffer[written] = ':';
            written += 1;
        }
        buffer[written] = digits[byte >> 4];
        buffer[written + 1] = digits[byte & 15];
        written += 2;
    }
    assert(written == 17);
    return buffer[0..written];
}

//
// Fills `out`, 4 bytes for IPv4 or 16 for IPv6, with the netmask of a prefix of
// `prefix_length` bits: that many one bits, then zero bits. Linux and Windows report an IPv6
// prefix length where node reports a netmask, so the platform code converts with this.
//
pub fn netmask_bytes(prefix_length: u32, out: []u8) void {
    assert(out.len == 4 or out.len == 16);
    assert(prefix_length <= out.len * 8);
    @memset(out, 0);
    var bit: u32 = 0;
    while (bit < prefix_length) {
        out[bit / 8] |= @as(u8, 0x80) >> @intCast(bit % 8);
        bit += 1;
    }
}

//
// Writes `value`, at most 255, in decimal into `buffer` and returns how many bytes it used.
//
pub fn write_decimal(buffer: []u8, value: u32) u32 {
    assert(buffer.len >= 3);
    assert(value <= 255);
    var digits: [3]u8 = undefined;
    var count: u32 = 0;
    var remaining = value;
    while (true) {
        digits[count] = @intCast('0' + remaining % 10);
        count += 1;
        remaining /= 10;
        if (remaining == 0) {
            break;
        }
    }
    var index: u32 = 0;
    while (index < count) {
        buffer[index] = digits[count - 1 - index];
        index += 1;
    }
    return count;
}

//
// Writes `value`, at most 65535, in lowercase hexadecimal without leading zeroes into
// `buffer` and returns how many bytes it used.
//
pub fn write_hexadecimal(buffer: []u8, value: u32) u32 {
    assert(buffer.len >= 4);
    assert(value <= 65535);
    const digits = "0123456789abcdef";
    var reversed: [4]u8 = undefined;
    var count: u32 = 0;
    var remaining = value;
    while (true) {
        reversed[count] = digits[remaining & 15];
        count += 1;
        remaining >>= 4;
        if (remaining == 0) {
            break;
        }
    }
    var index: u32 = 0;
    while (index < count) {
        buffer[index] = reversed[count - 1 - index];
        index += 1;
    }
    return count;
}

//
// Parses the numeric text of a DNS server address into a DnsServerAddress, for
// dns_exchange. The text is a dotted decimal IPv4 address, or a colon hexadecimal IPv6
// address with at most one "::" run and an optional dotted decimal last part, which may
// sit in square brackets and may end with a "%<number>" scope id. A scope name after the
// percent sign, a scope on an IPv4 address, a leading zero in a decimal part and every
// other text return null, so the caller reports the server text as invalid instead of
// sending a query to a different address than the one written.
//
pub fn parse_dns_server_address(text: []const u8) ?DnsServerAddress {
    assert(text.len < (1 << 32));
    if (text.len == 0 or text.len > 64) {
        return null;
    }
    var address_text = text;
    if (address_text[0] == '[') {
        if (address_text[address_text.len - 1] != ']') {
            return null;
        }
        address_text = address_text[1 .. address_text.len - 1];
        if (std.mem.indexOfScalar(u8, address_text, ':') == null) {
            return null;
        }
    }
    var scope_id: u32 = 0;
    if (std.mem.indexOfScalar(u8, address_text, '%')) |percent| {
        scope_id = __parse_scope_id(address_text[percent + 1 ..]) orelse return null;
        address_text = address_text[0..percent];
        if (std.mem.indexOfScalar(u8, address_text, ':') == null) {
            return null;
        }
    }
    var result: DnsServerAddress = .{
        .family = .ipv4,
        .address = std.mem.zeroes([16]u8),
        .scope_id = scope_id,
    };
    if (std.mem.indexOfScalar(u8, address_text, ':') != null) {
        result.family = .ipv6;
        if (!__parse_ipv6_address(address_text, &result.address)) {
            return null;
        }
        assert(result.family == .ipv6);
        return result;
    }
    assert(scope_id == 0);
    var ipv4: [4]u8 = undefined;
    if (!__parse_ipv4_address(address_text, &ipv4)) {
        return null;
    }
    @memcpy(result.address[0..4], &ipv4);
    assert(result.scope_id == 0);
    return result;
}

//
// Parses the decimal scope id after the percent sign of an IPv6 server address and
// returns it, or returns null for empty text, a non-digit, a sign or a value past the
// largest u32. A scope name returns null here, because resolving a name to an interface
// index needs an interface list this layer does not keep for one exchange.
//
pub fn __parse_scope_id(text: []const u8) ?u32 {
    assert(text.len < (1 << 32));
    if (text.len == 0 or text.len > 10) {
        return null;
    }
    var value: u64 = 0;
    for (text) |byte| {
        if (byte < '0' or byte > '9') {
            return null;
        }
        value = value * 10 + (byte - '0');
    }
    if (value > std.math.maxInt(u32)) {
        return null;
    }
    assert(value <= std.math.maxInt(u32));
    return @intCast(value);
}

//
// Parses a dotted decimal IPv4 address into the four bytes of `out`, in network order,
// and returns whether the text was one: four decimal parts from 0 to 255, each without a
// leading zero unless the part is the single digit zero, as inet_pton and node's
// net.isIPv4 accept them.
//
pub fn __parse_ipv4_address(text: []const u8, out: *[4]u8) bool {
    assert(text.len < (1 << 32));
    var parts: [4]u8 = undefined;
    var part_count: u32 = 0;
    var index: u32 = 0;
    while (index < text.len) {
        if (part_count == 4) {
            return false;
        }
        const start = index;
        var value: u32 = 0;
        while (index < text.len and text[index] != '.') {
            const byte = text[index];
            if (byte < '0' or byte > '9') {
                return false;
            }
            value = value * 10 + (byte - '0');
            index += 1;
        }
        const digits = index - start;
        if (digits == 0 or digits > 3 or value > 255) {
            return false;
        }
        if (digits > 1 and text[start] == '0') {
            return false;
        }
        parts[part_count] = @intCast(value);
        part_count += 1;
        if (index < text.len) {
            assert(text[index] == '.');
            index += 1;
            if (index == text.len) {
                return false;
            }
        }
    }
    if (part_count != 4) {
        return false;
    }
    out.* = parts;
    assert(part_count == 4);
    return true;
}

//
// Returns the value of one hexadecimal digit, in either case, or null for every other
// byte, for the IPv6 address parser.
//
pub fn __hex_digit_value(byte: u8) ?u32 {
    if (byte >= '0' and byte <= '9') {
        return byte - '0';
    }
    if (byte >= 'a' and byte <= 'f') {
        return byte - 'a' + 10;
    }
    if (byte >= 'A' and byte <= 'F') {
        return byte - 'A' + 10;
    }
    assert(byte != '0');
    return null;
}

//
// Parses one side of an IPv6 address, the colon separated groups before or after a "::"
// run or the whole address when there is no run, into the first groups of `groups` and
// returns how many groups it held. A dotted decimal part counts as two groups and is
// accepted only as the last part of the side and only when `ipv4_at_end` is set, which
// the caller sets for the side that ends the address. Empty text holds no groups. Every
// other text returns null: a group of more than four hexadecimal digits, an empty group
// from a single colon at either end or doubled, and more than eight groups in all.
//
pub fn __parse_ipv6_side(text: []const u8, groups: *[8]u16, ipv4_at_end: bool) ?u32 {
    assert(text.len < (1 << 32));
    if (text.len == 0) {
        return 0;
    }
    var count: u32 = 0;
    var index: u32 = 0;
    while (index < text.len) {
        if (count == 8) {
            return null;
        }
        const start = index;
        while (index < text.len and text[index] != ':') {
            index += 1;
        }
        const part = text[start..index];
        if (part.len == 0) {
            return null;
        }
        if (std.mem.indexOfScalar(u8, part, '.') != null) {
            if (!ipv4_at_end or index != text.len or count > 6) {
                return null;
            }
            var ipv4: [4]u8 = undefined;
            if (!__parse_ipv4_address(part, &ipv4)) {
                return null;
            }
            groups[count] = (@as(u16, ipv4[0]) << 8) | ipv4[1];
            groups[count + 1] = (@as(u16, ipv4[2]) << 8) | ipv4[3];
            count += 2;
        } else {
            if (part.len > 4) {
                return null;
            }
            var value: u32 = 0;
            for (part) |byte| {
                const digit = __hex_digit_value(byte) orelse return null;
                value = value * 16 + digit;
            }
            assert(value <= 65535);
            groups[count] = @intCast(value);
            count += 1;
        }
        if (index < text.len) {
            assert(text[index] == ':');
            index += 1;
            if (index == text.len) {
                return null;
            }
        }
    }
    assert(count <= 8);
    return count;
}

//
// Parses a colon hexadecimal IPv6 address into the sixteen bytes of `out`, in network
// order, and returns whether the text was one. At most one "::" run stands for one or
// more zero groups, and the last part may be a dotted decimal IPv4 address holding the
// last two groups. Without a "::" run the text holds eight groups, or six groups and a
// dotted decimal part.
//
pub fn __parse_ipv6_address(text: []const u8, out: *[16]u8) bool {
    assert(text.len < (1 << 32));
    if (text.len < 2 or text.len > 45) {
        return false;
    }
    var compression: ?u32 = null;
    var index: u32 = 0;
    while (index + 1 < text.len) {
        if (text[index] == ':' and text[index + 1] == ':') {
            if (compression != null) {
                return false;
            }
            compression = index;
            index += 2;
        } else {
            index += 1;
        }
    }
    var groups = std.mem.zeroes([8]u16);
    if (compression) |at| {
        var head: [8]u16 = undefined;
        var tail: [8]u16 = undefined;
        const head_count = __parse_ipv6_side(text[0..at], &head, false) orelse return false;
        const tail_count = __parse_ipv6_side(text[at + 2 ..], &tail, true) orelse return false;
        if (head_count + tail_count > 7) {
            return false;
        }
        @memcpy(groups[0..head_count], head[0..head_count]);
        @memcpy(groups[8 - tail_count ..], tail[0..tail_count]);
    } else {
        const count = __parse_ipv6_side(text, &groups, true) orelse return false;
        if (count != 8) {
            return false;
        }
    }
    for (groups, 0..) |group, group_index| {
        out[group_index * 2] = @intCast(group >> 8);
        out[group_index * 2 + 1] = @intCast(group & 255);
    }
    assert(groups.len == 8);
    return true;
}

//
// Writes the socket address of `server` at `port` into `out`, which must hold 28 bytes,
// zeroes the rest of those 28 bytes and returns the length to pass to sendto: 16 for IPv4
// and 28 for IPv6. `family_value` is the operating system's AF_INET or AF_INET6 number
// for the server's family. With `length_byte` set, for macOS, the first byte holds the
// length and the second the family; without it, for Linux and Windows, the first two
// bytes hold the family in native byte order. The port and the address go in network
// order, the IPv6 flow information is zero and the scope id goes in native byte order,
// as struct sockaddr_in and struct sockaddr_in6 lay them out on each system.
//
pub fn build_dns_sockaddr(
    server: *const DnsServerAddress,
    port: u16,
    family_value: u16,
    length_byte: bool,
    out: []u8,
) u32 {
    assert(out.len >= 28);
    assert(family_value > 0);
    var length: u32 = 16;
    if (server.family == .ipv6) {
        length = 28;
    }
    @memset(out[0..28], 0);
    if (length_byte) {
        assert(family_value < 256);
        out[0] = @intCast(length);
        out[1] = @intCast(family_value);
    } else {
        std.mem.writeInt(u16, out[0..2], family_value, .native);
    }
    std.mem.writeInt(u16, out[2..4], port, .big);
    if (server.family == .ipv4) {
        assert(server.scope_id == 0);
        @memcpy(out[4..8], server.address[0..4]);
    } else {
        @memcpy(out[8..24], &server.address);
        std.mem.writeInt(u32, out[24..28], server.scope_id, .native);
    }
    assert(length == 16 or length == 28);
    return length;
}

//
// Returns whether the socket address in `source`, as recvfrom filled it, is `server` at
// `port`, in the layout build_dns_sockaddr writes for the same `family_value` and
// `length_byte`, so dns_exchange takes a response only from the server it queried and
// waits on past a datagram from anywhere else. An unspecified server address, all zero
// bytes, matches any source address of its family at the port, because the system picks
// the interface for such a server and the reply comes from the address it picked. A
// server scope id other than zero must match the source scope id.
//
pub fn dns_source_matches(
    server: *const DnsServerAddress,
    port: u16,
    family_value: u16,
    length_byte: bool,
    source: []const u8,
) bool {
    assert(family_value > 0);
    var length: u32 = 16;
    if (server.family == .ipv6) {
        length = 28;
    }
    if (source.len < length) {
        return false;
    }
    if (length_byte) {
        if (source[1] != family_value) {
            return false;
        }
    } else {
        if (std.mem.readInt(u16, source[0..2], .native) != family_value) {
            return false;
        }
    }
    if (std.mem.readInt(u16, source[2..4], .big) != port) {
        return false;
    }
    const unspecified = std.mem.allEqual(u8, &server.address, 0);
    if (server.family == .ipv4) {
        assert(server.scope_id == 0);
        if (!unspecified and !std.mem.eql(u8, source[4..8], server.address[0..4])) {
            return false;
        }
    } else {
        if (!unspecified and !std.mem.eql(u8, source[8..24], &server.address)) {
            return false;
        }
        if (server.scope_id != 0) {
            if (std.mem.readInt(u32, source[24..28], .native) != server.scope_id) {
                return false;
            }
        }
    }
    assert(source.len >= length);
    return true;
}

//
// Returns the monotonic nanosecond count at which a wait of `timeout_milliseconds`
// starting at `now_nanoseconds` ends, held at the largest u64 when the end is past what
// a u64 holds, for the dns_exchange waits.
//
pub fn dns_deadline_nanoseconds(now_nanoseconds: u64, timeout_milliseconds: u32) u64 {
    const wait: u64 = @as(u64, timeout_milliseconds) * std.time.ns_per_ms;
    assert(wait <= @as(u64, std.math.maxInt(u32)) * std.time.ns_per_ms);
    if (now_nanoseconds > std.math.maxInt(u64) - wait) {
        return std.math.maxInt(u64);
    }
    assert(now_nanoseconds + wait >= now_nanoseconds);
    return now_nanoseconds + wait;
}

//
// Returns the nanoseconds from `now_nanoseconds` to `deadline_nanoseconds`, or zero when
// the deadline has passed, for the dns_exchange waits.
//
pub fn dns_remaining_nanoseconds(deadline_nanoseconds: u64, now_nanoseconds: u64) u64 {
    if (now_nanoseconds >= deadline_nanoseconds) {
        return 0;
    }
    assert(deadline_nanoseconds > now_nanoseconds);
    return deadline_nanoseconds - now_nanoseconds;
}

//
// Writes the value of the environment variable `name` into `buffer` as WTF-8 and returns it,
// or returns null when the variable is not set or its value does not fit, for os.homedir,
// os.tmpdir and process.env. On Linux the value comes from the overlay set_environment
// maintains, over the environment table the program started with, or over /proc/self/environ
// in a test platform with no table, because the runtime links no C library to read the live
// environment through.
//
pub fn environment_variable(platform: *const Platform, name: []const u8, buffer: []u8) ?[]u8 {
    assert(name.len > 0);
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.environment_variable_from(platform.environment, name, buffer);
        },
        .macos => {
            return platform_macos.environment_variable(platform.imports, name, buffer);
        },
        .windows => {
            return platform_windows.environment_variable(platform.imports, name, buffer);
        },
    }
}

//
// Writes the host name into `buffer` as WTF-8 and returns it, or returns null when it does
// not fit or cannot be read, for os.hostname.
//
pub fn host_name(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.host_name(buffer);
        },
        .macos => {
            return platform_macos.host_name(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.host_name(platform.imports, buffer);
        },
    }
}

//
// Writes the operating system release into `buffer` as WTF-8 and returns it, or returns null
// when it does not fit or cannot be read, for os.release: the uname release on Linux and
// macOS, and the NT version such as "10.0.26100" on Windows.
//
pub fn system_release(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.system_release(buffer);
        },
        .macos => {
            return platform_macos.system_release(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.system_release(platform.imports, buffer);
        },
    }
}

//
// Writes the operating system version into `buffer` as WTF-8 and returns it, or returns null
// when it does not fit or cannot be read, for os.version: the uname version on Linux and
// macOS, and the Windows product name such as "Windows 11 Pro" on Windows.
//
pub fn system_version(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.system_version(buffer);
        },
        .macos => {
            return platform_macos.system_version(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.system_version(platform.imports, buffer);
        },
    }
}

//
// Writes the machine name into `buffer` as WTF-8 and returns it, or returns null when it does
// not fit or cannot be read, for os.machine: the uname machine on Linux and macOS, such as
// "x86_64" or "arm64", and the processor architecture name on Windows.
//
pub fn machine_name(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.machine_name(buffer);
        },
        .macos => {
            return platform_macos.machine_name(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.machine_name(platform.imports, buffer);
        },
    }
}

//
// Returns the total memory of the system in bytes, for os.totalmem, or zero when the system
// does not report it.
//
pub fn total_memory(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.total_memory();
        },
        .macos => {
            return platform_macos.total_memory(platform.imports);
        },
        .windows => {
            return platform_windows.total_memory(platform.imports);
        },
    }
}

//
// Returns the free memory of the system in bytes, for os.freemem, or zero when the system
// does not report it. Each platform counts what node counts there: the memory available for
// new work on Linux, the free pages on macOS and the available physical memory on Windows.
//
pub fn free_memory(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.free_memory();
        },
        .macos => {
            return platform_macos.free_memory(platform.imports);
        },
        .windows => {
            return platform_windows.free_memory(platform.imports);
        },
    }
}

//
// libuv's uv_get_constrained_memory, for process.constrainedMemory: the memory limit the
// system puts on the process, or zero when there is none or it is unknown, as Windows's
// libuv always answers.
//
pub fn constrained_memory(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.constrained_memory();
        },
        .macos => {
            return platform_macos.constrained_memory(platform.imports);
        },
        .windows => {
            return 0;
        },
    }
}

//
// libuv's uv_get_available_memory, for process.availableMemory: the memory the process may
// still use. Windows's libuv answers with the free memory.
//
pub fn available_memory(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.available_memory();
        },
        .macos => {
            return platform_macos.available_memory(platform.imports);
        },
        .windows => {
            return platform_windows.free_memory(platform.imports);
        },
    }
}

//
// Returns how many seconds the system has been running, for os.uptime, or zero when the
// system does not report it.
//
pub fn uptime_seconds(platform: *const Platform) f64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.uptime_seconds();
        },
        .macos => {
            return platform_macos.uptime_seconds(platform.imports);
        },
        .windows => {
            return platform_windows.uptime_seconds(platform.imports);
        },
    }
}

//
// Returns the load averages of the last 1, 5 and 15 minutes, for os.loadavg. Windows has no
// load average, so it returns zeroes there, as node does.
//
pub fn load_average(platform: *const Platform) [3]f64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.load_average();
        },
        .macos => {
            return platform_macos.load_average(platform.imports);
        },
        .windows => {
            return platform_windows.load_average(platform.imports);
        },
    }
}

//
// Returns how many processors the process can use at once, for os.availableParallelism,
// always at least one: the processors of its affinity mask on Linux, the logical processors
// on macOS and the active processors on Windows.
//
pub fn available_parallelism(platform: *const Platform) u32 {
    var count: u32 = 1;
    switch (platform.os) {
        .linux => {
            count = platform_linux.available_parallelism();
        },
        .macos => {
            count = platform_macos.available_parallelism(platform.imports);
        },
        .windows => {
            count = platform_windows.available_parallelism(platform.imports);
        },
    }
    if (count == 0) {
        count = 1;
    }
    assert(count >= 1);
    return count;
}

//
// Fills `out` with one entry per processor, up to out.len entries, and returns how many were
// filled, for os.cpus. A system with more processors than out.len is cut short at out.len.
//
pub fn cpu_infos(platform: *const Platform, out: []CpuInfo) u32 {
    assert(out.len > 0);
    assert(out.len < (1 << 32));
    var count: u32 = 0;
    switch (platform.os) {
        .linux => {
            count = platform_linux.cpu_infos(out);
        },
        .macos => {
            count = platform_macos.cpu_infos(platform.imports, out);
        },
        .windows => {
            count = platform_windows.cpu_infos(platform.imports, out);
        },
    }
    assert(count <= out.len);
    return count;
}

//
// Fills `out` with one entry per network address, up to out.len entries, and returns how
// many were filled, for os.networkInterfaces. A system with more addresses than out.len is
// cut short at out.len.
//
pub fn network_addresses(platform: *const Platform, out: []NetworkAddress) u32 {
    assert(out.len > 0);
    assert(out.len < (1 << 32));
    var count: u32 = 0;
    switch (platform.os) {
        .linux => {
            count = platform_linux.network_addresses(out);
        },
        .macos => {
            count = platform_macos.network_addresses(platform.imports, out);
        },
        .windows => {
            count = platform_windows.network_addresses(platform.imports, out);
        },
    }
    assert(count <= out.len);
    return count;
}

//
// Fills `out` with the user the process runs as and returns whether the system named one,
// for os.userInfo. False means node would throw, as it does when no password entry matches
// the user id on Linux or macOS.
//
pub fn user_info(platform: *const Platform, out: *UserInfo) bool {
    switch (platform.os) {
        .linux => {
            return platform_linux.user_info(out);
        },
        .macos => {
            return platform_macos.user_info(platform.imports, out);
        },
        .windows => {
            return platform_windows.user_info(platform.imports, out);
        },
    }
}

//
// Returns the scheduling priority of the process `pid`, or of this process when pid is zero,
// for os.getPriority, or the system error number that stopped the read. The priority runs
// from -20, the highest, to 19, the lowest; on Windows it is one of -20, -14, -7, 0, 10 and
// 19, the values of the six priority classes.
//
pub fn priority_of(platform: *const Platform, pid: i64) PriorityResult {
    assert(pid >= 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.priority_of(pid);
        },
        .macos => {
            return platform_macos.priority_of(platform.imports, pid);
        },
        .windows => {
            return platform_windows.priority_of(platform.imports, pid);
        },
    }
}

//
// Sets the scheduling priority of the process `pid`, or of this process when pid is zero, to
// `priority`, for os.setPriority. Returns null when the system set it, or the system error
// number that stopped it, an errno on Linux and macOS and a Windows error code on Windows.
// On Windows the priority maps to a priority class: below -14 the realtime class, -14 to -8
// high, -7 to -1 above normal, 0 to 9 normal, 10 to 18 below normal and 19 idle, so each of
// node's six priority constants reads back as itself.
//
pub fn set_priority(platform: *const Platform, pid: i64, priority: i32) ?i32 {
    assert(pid >= 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.set_priority(pid, priority);
        },
        .macos => {
            return platform_macos.set_priority(platform.imports, pid, priority);
        },
        .windows => {
            return platform_windows.set_priority(platform.imports, pid, priority);
        },
    }
}

//
// The real and effective user and group ids of the process, for process.getuid,
// process.geteuid, process.getgid and process.getegid.
//
pub const Ids = struct {
    //
    // The real user id.
    //
    user: u32,

    //
    // The effective user id.
    //
    effective_user: u32,

    //
    // The real group id.
    //
    group: u32,

    //
    // The effective group id.
    //
    effective_group: u32,
};

//
// The processor time the process has used, for process.cpuUsage, in microseconds so no
// floating point is needed at this layer.
//
pub const CpuUsage = struct {
    //
    // Microseconds running user code.
    //
    user_microseconds: u64,

    //
    // Microseconds running kernel code.
    //
    system_microseconds: u64,
};

//
// The resource use of the process, for process.resourceUsage, in the units getrusage
// reports: microseconds, kilobytes and counts. Windows reports only the times, the peak
// working set and the page fault count; the other fields are zero there.
//
pub const ResourceUsage = struct {
    //
    // Microseconds running user code.
    //
    user_microseconds: u64,

    //
    // Microseconds running kernel code.
    //
    system_microseconds: u64,

    //
    // The largest resident set size, in kilobytes. On macOS getrusage reports bytes and
    // the platform code converts; on Windows it is the peak working set size.
    //
    max_rss_kilobytes: u64,

    //
    // The shared memory size, in kilobytes.
    //
    shared_memory_kilobytes: u64,

    //
    // The unshared data size, in kilobytes.
    //
    unshared_data_kilobytes: u64,

    //
    // The unshared stack size, in kilobytes.
    //
    unshared_stack_kilobytes: u64,

    //
    // Page faults that needed no input or output.
    //
    minor_page_faults: u64,

    //
    // Page faults that needed input or output.
    //
    major_page_faults: u64,

    //
    // Times the process was swapped out.
    //
    swapped_out: u64,

    //
    // File system input operations.
    //
    fs_read: u64,

    //
    // File system output operations.
    //
    fs_write: u64,

    //
    // Interprocess messages sent.
    //
    ipc_sent: u64,

    //
    // Interprocess messages received.
    //
    ipc_received: u64,

    //
    // Signals received.
    //
    signals_received: u64,

    //
    // Voluntary context switches.
    //
    voluntary_context_switches: u64,

    //
    // Involuntary context switches.
    //
    involuntary_context_switches: u64,
};

//
// The signals that have arrived and not yet been taken, one bit per signal number. This is
// a global because a signal handler runs between any two instructions with no Runtime to
// reach, and on Windows the console control handler runs on a thread the system makes; the
// handler can only record the signal here for the event loop to take. A generated program
// has one process and one runtime, so the mask belongs to the program. Test runtimes in
// one test process share it, which the tests allow for by taking the mask before they use
// it.
//
pub var pending_signal_mask: std.atomic.Value(u64) = .init(0);

//
// Records that signal `signal` arrived, for the event loop to take with
// take_pending_signals. Called from the signal handlers, so its whole work is setting the
// signal's bit. Signals of 64 and above have no bit and are not recorded; the standard
// signals of Linux and macOS are below 32 and the real-time signals start at 32, so a
// real-time signal above 63 is dropped.
//
pub fn record_pending_signal(signal: u32) void {
    if (signal > 0 and signal < 64) {
        _ = pending_signal_mask.fetchOr(@as(u64, 1) << @intCast(signal), .seq_cst);
    }
}

//
// Returns how many entries the table at `table` holds: addresses of zero-terminated
// strings, ended by a zero address, as the argument and environment tables are laid out.
// A zero table holds none. The count stops at a million, far past any real table, so a
// corrupt table cannot loop for ever.
//
pub fn count_string_table(table: u64) u32 {
    if (table == 0) {
        return 0;
    }
    const entries: [*]const u64 = @ptrFromInt(table);
    var count: u32 = 0;
    while (count < 1_000_000 and entries[count] != 0) {
        count += 1;
    }
    assert(count <= 1_000_000);
    return count;
}

//
// Returns the text of entry `index` of the table at `table`, without its zero byte, or
// null when the table is zero, the index is past the end, or the text is longer than
// 16 MiB. The text is borrowed from the table, which the system owns.
//
pub fn string_table_entry(table: u64, index: u32) ?[]const u8 {
    if (table == 0) {
        return null;
    }
    if (index >= count_string_table(table)) {
        return null;
    }
    const entries: [*]const u64 = @ptrFromInt(table);
    const text: [*]const u8 = @ptrFromInt(entries[index]);
    var length: u32 = 0;
    while (length < 16 * 1024 * 1024 and text[length] != 0) {
        length += 1;
    }
    if (text[length] != 0) {
        return null;
    }
    return text[0..length];
}

//
// Copies entry `index` of the table at `table` into `buffer` and returns it, or returns
// null when there is no such entry or it does not fit.
//
pub fn copy_string_table_entry(table: u64, index: u32, buffer: []u8) ?[]u8 {
    const text = string_table_entry(table, index) orelse return null;
    if (text.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..text.len], text);
    assert(text.len <= buffer.len);
    return buffer[0..text.len];
}

//
// Returns how many arguments the program was started with, for process.argv. On Windows
// the count comes from parsing the command line GetCommandLineW returns, with the rules
// CommandLineToArgvW uses.
//
pub fn argument_count(platform: *const Platform) u32 {
    switch (platform.os) {
        .linux, .macos => {
            return count_string_table(platform.arguments);
        },
        .windows => {
            return platform_windows.argument_count(platform.imports);
        },
    }
}

//
// Writes argument `index` into `buffer` as WTF-8 and returns it, or returns null when the
// index is out of range or the argument does not fit, for process.argv.
//
pub fn argument_at(platform: *const Platform, index: u32, buffer: []u8) ?[]u8 {
    switch (platform.os) {
        .linux, .macos => {
            return copy_string_table_entry(platform.arguments, index, buffer);
        },
        .windows => {
            return platform_windows.argument_at(platform.imports, index, buffer);
        },
    }
}

//
// Returns how many environment variables the process has now, for process.env. Changes
// made with set_environment are counted: on Linux the overlay over the starting table is
// counted, on macOS and Windows the live environment is read each time. On Windows the
// entries that start with '=', which hold each drive's current directory and are not
// variables node reports, are not counted.
//
pub fn environment_count(platform: *const Platform) u32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.environment_count(platform.environment);
        },
        .macos => {
            return count_string_table(platform_macos.environment_table(platform.imports));
        },
        .windows => {
            return platform_windows.environment_count(platform.imports);
        },
    }
}

//
// Writes environment entry `index` into `buffer` as the whole "NAME=value" text in WTF-8
// and returns it, or returns null when the index is out of range or the entry does not
// fit, for process.env. The order is the system's order, with the Linux overlay's added
// variables after the starting ones.
//
pub fn environment_at(platform: *const Platform, index: u32, buffer: []u8) ?[]u8 {
    switch (platform.os) {
        .linux => {
            return platform_linux.environment_at(platform.environment, index, buffer);
        },
        .macos => {
            const table = platform_macos.environment_table(platform.imports);
            return copy_string_table_entry(table, index, buffer);
        },
        .windows => {
            return platform_windows.environment_at(platform.imports, index, buffer);
        },
    }
}

//
// Calls `visitor.visit(entry)` with each environment entry environment_at reports, in its
// order, the whole "NAME=value" text in WTF-8 written into `buffer`, until a visit returns
// false; an entry that does not fit is passed over. `visitor` is a pointer to a value with a
// `visit(self, entry: []const u8) bool` method. Linux reads every entry in one pass, because
// its environment_at looks again at the entries before an index to find it; macOS and
// Windows go through environment_at, which costs little there.
//
pub fn environment_each(platform: *const Platform, buffer: []u8, visitor: anytype) void {
    switch (platform.os) {
        .linux => {
            platform_linux.environment_each(platform.environment, buffer, visitor);
        },
        .macos, .windows => {
            const count = environment_count(platform);
            var index: u32 = 0;
            while (index < count) : (index += 1) {
                const entry = environment_at(platform, index, buffer) orelse continue;
                if (!visitor.visit(entry)) {
                    return;
                }
            }
        },
    }
}

//
// Sets environment variable `name` to `value`, or removes it when `value` is null, for
// process.env assignment and delete. Returns whether the system accepted the change. On
// macOS and Windows the live environment changes, so a child process would see it. On
// Linux there is no C library to change the environment through and the starting table
// cannot grow, so the change is kept in the overlay in platform-linux.zig, which
// environment_variable, environment_count and environment_at read; a child process
// started by other means would not see it. The name must not be empty or hold '='.
//
pub fn set_environment(platform: *const Platform, name: []const u8, value: ?[]const u8) bool {
    assert(name.len > 0);
    assert(std.mem.indexOfScalar(u8, name, '=') == null);
    switch (platform.os) {
        .linux => {
            return platform_linux.set_environment(name, value);
        },
        .macos => {
            return platform_macos.set_environment(platform.imports, name, value);
        },
        .windows => {
            return platform_windows.set_environment(platform.imports, name, value);
        },
    }
}

//
// Writes the absolute path of the executable file into `buffer` as WTF-8 and returns it,
// or returns null when it does not fit or cannot be read, for process.execPath. Linux
// reads the /proc/self/exe link, macOS resolves _NSGetExecutablePath with realpath, and
// Windows calls GetModuleFileNameW.
//
pub fn executable_path(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.executable_path(buffer);
        },
        .macos => {
            return platform_macos.executable_path(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.executable_path(platform.imports, buffer);
        },
    }
}

//
// Returns the id of the process that started this one, for process.ppid, or zero when
// there is none or it cannot be read.
//
pub fn parent_process_id(platform: *const Platform) u32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.parent_process_id();
        },
        .macos => {
            return platform_macos.parent_process_id(platform.imports);
        },
        .windows => {
            return platform_windows.parent_process_id(platform.imports);
        },
    }
}

//
// Returns the real and effective user and group ids of the process, or null on Windows,
// which has no such ids and where node leaves process.getuid and its kin undefined.
//
pub fn process_ids(platform: *const Platform) ?Ids {
    switch (platform.os) {
        .linux => {
            return platform_linux.process_ids();
        },
        .macos => {
            return platform_macos.process_ids(platform.imports);
        },
        .windows => {
            return null;
        },
    }
}

//
// Sets the real user id, or the effective user id when `effective` is set, for
// process.setuid and process.seteuid. Returns null when the system set it, or the errno
// that stopped it. On Windows it returns ENOSYS, 38, as there is no user id to set.
//
pub fn set_user_id(platform: *const Platform, id: u32, effective: bool) ?i32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.set_user_id(id, effective);
        },
        .macos => {
            return platform_macos.set_user_id(platform.imports, id, effective);
        },
        .windows => {
            return 38;
        },
    }
}

//
// Sets the real group id, or the effective group id when `effective` is set, for
// process.setgid and process.setegid. Returns null when the system set it, or the errno
// that stopped it. On Windows it returns ENOSYS, 38.
//
pub fn set_group_id(platform: *const Platform, id: u32, effective: bool) ?i32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.set_group_id(id, effective);
        },
        .macos => {
            return platform_macos.set_group_id(platform.imports, id, effective);
        },
        .windows => {
            return 38;
        },
    }
}

//
// Returns the descriptor this process reads and writes for the descriptor `index` its parent
// gave it, such as the IPC channel NODE_CHANNEL_FD names: the index itself on Linux and
// macOS, and on Windows the handle the C runtime descriptor table of the startup
// information holds at the index, or -1 when it holds none.
//
pub fn inherited_descriptor(platform: *const Platform, index: u32) i64 {
    switch (platform.os) {
        .linux, .macos => {
            return index;
        },
        .windows => {
            const handle = platform_windows.inherited_handle(platform.imports, index) orelse
                return -1;
            return @bitCast(handle);
        },
    }
}

//
// Reads the supplementary group ids of the process into `out`, for process.getgroups. Windows
// has no such ids and gives ENOSYS, 38; node leaves process.getgroups undefined there.
//
pub fn get_groups(platform: *const Platform, out: []u32) GroupsResult {
    assert(out.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.get_groups(out);
        },
        .macos => {
            return platform_macos.get_groups(platform.imports, out);
        },
        .windows => {
            return .{
                .system_error = 38,
            };
        },
    }
}

//
// Sets the supplementary group ids of the process, for process.setgroups. Returns null when
// the system set them, or the errno that stopped it, ENOSYS, 38, on Windows.
//
pub fn set_groups(platform: *const Platform, ids: []const u32) ?i32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.set_groups(ids);
        },
        .macos => {
            return platform_macos.set_groups(platform.imports, ids);
        },
        .windows => {
            return 38;
        },
    }
}

//
// Returns the user id of the user named `name` from the system's user database, or null when
// it has none, as getpwnam_r finds none: /etc/passwd on Linux and getpwnam on macOS.
//
pub fn user_id_by_name(platform: *const Platform, name: []const u8) ?u32 {
    assert(name.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.user_id_by_name(name);
        },
        .macos => {
            return platform_macos.user_id_by_name(platform.imports, name);
        },
        .windows => {
            return null;
        },
    }
}

//
// Copies the name of the user whose id is `id` from the system's user database into `out`
// and returns it, or null when it has none, as getpwuid_r finds none.
//
pub fn user_name_by_id(platform: *const Platform, id: u32, out: []u8) ?[]u8 {
    assert(out.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.user_name_by_id(id, out);
        },
        .macos => {
            return platform_macos.user_name_by_id(platform.imports, id, out);
        },
        .windows => {
            return null;
        },
    }
}

//
// Returns the group id of the group named `name` from the system's group database, or null
// when it has none, as getgrnam_r finds none: /etc/group on Linux and getgrnam on macOS.
//
pub fn group_id_by_name(platform: *const Platform, name: []const u8) ?u32 {
    assert(name.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.group_id_by_name(name);
        },
        .macos => {
            return platform_macos.group_id_by_name(platform.imports, name);
        },
        .windows => {
            return null;
        },
    }
}

//
// Sets the supplementary groups to those `user` belongs to and `extra_group`, as initgroups
// does, for process.initgroups. Returns null when the system set them, or the errno that
// stopped it, ENOSYS, 38, on Windows.
//
pub fn init_groups(platform: *const Platform, user: []const u8, extra_group: u32) ?i32 {
    assert(user.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.init_groups(user, extra_group);
        },
        .macos => {
            return platform_macos.init_groups(platform.imports, user, extra_group);
        },
        .windows => {
            return 38;
        },
    }
}

//
// Changes the current directory to `path`, for process.chdir. Returns null when the
// system changed it, or the error number that stopped it: an errno on Linux and macOS
// and a Windows error code on Windows.
//
pub fn change_directory(platform: *const Platform, path: []const u8) ?i32 {
    assert(path.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.change_directory(path);
        },
        .macos => {
            return platform_macos.change_directory(platform.imports, path);
        },
        .windows => {
            return platform_windows.change_directory(platform.imports, path);
        },
    }
}

//
// Replaces the running program with the one at `path`, given the null-terminated argument
// and environment lists, for process.execve on Linux and macOS, where it is execve.
// Returns only when the system refused, with the errno that stopped it. Windows has no
// such call, and process.execve refuses there before reaching this.
//
pub fn replace_program(
    platform: *const Platform,
    path: [*:0]const u8,
    arguments: [*:null]const ?[*:0]const u8,
    environment: [*:null]const ?[*:0]const u8,
) i32 {
    assert(platform.os != .windows);
    switch (platform.os) {
        .linux => {
            return platform_linux.replace_program(path, arguments, environment);
        },
        .macos => {
            return platform_macos.replace_program(platform.imports, path, arguments, environment);
        },
        .windows => unreachable,
    }
}

//
// Sets the file mode creation mask to `mask` and returns the mask it replaced, for
// process.umask. Only the low nine bits are kept. Windows has no such mask, so the
// platform keeps the value itself, starting at 0o022, and returns the previous kept
// value; no file creation reads it there.
//
pub fn file_mode_mask(platform: *const Platform, mask: u32) u32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.file_mode_mask(mask);
        },
        .macos => {
            return platform_macos.file_mode_mask(platform.imports, mask);
        },
        .windows => {
            return platform_windows.file_mode_mask(mask);
        },
    }
}

//
// Sends signal `signal` to process `pid`, for process.kill. Signal zero sends no signal
// and only checks that the process exists and may be signalled. Returns null when the
// system sent it, or the error number that stopped it: an errno on Linux and macOS, a
// Windows error code on Windows, and 22 for a signal Windows cannot send. On Windows
// only SIGKILL, 9, and SIGTERM, 15, do anything, and both end the process with
// TerminateProcess and exit code 1; there is no way to deliver another signal there.
// A negative pid on Linux and macOS names a process group, as kill defines it.
//
pub fn kill_process(platform: *const Platform, pid: i64, signal: u32) ?i32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.kill_process(pid, signal);
        },
        .macos => {
            return platform_macos.kill_process(platform.imports, pid, signal);
        },
        .windows => {
            return platform_windows.kill_process(platform.imports, pid, signal);
        },
    }
}

//
// Returns the processor time the process has used, for process.cpuUsage, from the same
// reading resource_usage makes.
//
pub fn cpu_usage(platform: *const Platform) CpuUsage {
    const usage = resource_usage(platform);
    return .{
        .user_microseconds = usage.user_microseconds,
        .system_microseconds = usage.system_microseconds,
    };
}

//
// Returns the resource use of the process, for process.resourceUsage: getrusage on Linux
// and macOS, GetProcessTimes and K32GetProcessMemoryInfo on Windows.
//
pub fn resource_usage(platform: *const Platform) ResourceUsage {
    switch (platform.os) {
        .linux => {
            return platform_linux.resource_usage();
        },
        .macos => {
            return platform_macos.resource_usage(platform.imports);
        },
        .windows => {
            return platform_windows.resource_usage(platform.imports);
        },
    }
}

//
// Returns whether `stream` is a terminal, for process.stdin.isTTY and its kin: a TCGETS
// ioctl on Linux, isatty on macOS and GetConsoleMode on Windows.
//
pub fn stream_is_tty(platform: *const Platform, stream: Stream) bool {
    var handle = platform.standard_input;
    if (stream == .standard_output) {
        handle = platform.standard_output;
    }
    if (stream == .standard_error) {
        handle = platform.standard_error;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.stream_is_tty(@intFromEnum(stream));
        },
        .macos => {
            return platform_macos.stream_is_tty(platform.imports, @intFromEnum(stream));
        },
        .windows => {
            return platform_windows.stream_is_tty(platform.imports, handle);
        },
    }
}

//
// Returns the Windows handle of descriptor `fd` where it is one of the
// three standard streams, or zero where it is not, because the runtime
// holds no table from a descriptor past those to its handle.
//
pub fn handle_of_fd(platform: *const Platform, fd: i64) u64 {
    assert(fd >= 0);
    if (fd == 0) {
        return platform.standard_input;
    }
    if (fd == 1) {
        return platform.standard_output;
    }
    if (fd == 2) {
        return platform.standard_error;
    }
    return 0;
}

//
// Returns whether descriptor `fd` is a terminal, for node:tty's isatty: a
// TCGETS ioctl on Linux, isatty on macOS and GetConsoleMode on Windows,
// where only the three standard streams can answer.
//
pub fn fd_is_tty(platform: *const Platform, fd: i64) bool {
    assert(fd >= 0);
    assert(fd <= 2147483647);
    switch (platform.os) {
        .linux => {
            return platform_linux.stream_is_tty(@intCast(fd));
        },
        .macos => {
            return platform_macos.stream_is_tty(platform.imports, @intCast(fd));
        },
        .windows => {
            return platform_windows.stream_is_tty(platform.imports, handle_of_fd(platform, fd));
        },
    }
}

//
// Reads the window size of terminal descriptor `fd` into `columns` and
// `rows`, for node:tty. Returns zero, or the negative of the error number,
// ENOTTY where the descriptor is no terminal. On Windows only the three
// standard streams can answer.
//
pub fn terminal_size(platform: *const Platform, fd: i64, columns: *u32, rows: *u32) i32 {
    assert(fd >= 0);
    assert(fd <= 2147483647);
    switch (platform.os) {
        .linux => {
            return platform_linux.terminal_size(@intCast(fd), columns, rows);
        },
        .macos => {
            return platform_macos.terminal_size(platform.imports, @intCast(fd), columns, rows);
        },
        .windows => {
            const handle = handle_of_fd(platform, fd);
            return platform_windows.terminal_size(platform.imports, handle, columns, rows);
        },
    }
}

//
// Puts terminal descriptor `fd` in mode `mode`, for node:tty's setRawMode:
// zero restores the settings in `saved` where `saved_valid` holds, and
// does no work where it does not, and modes 2 and 3 save the current
// settings first where none are saved. The caller keeps `saved`, at least
// 72 bytes, with the stream, so two streams restore their own settings.
// Returns zero, or the negative of the error number, ENOTTY where the
// descriptor is no terminal. On Windows only the three standard streams
// can answer.
//
pub fn terminal_set_mode(
    platform: *const Platform,
    fd: i64,
    mode: u32,
    saved: []u8,
    saved_valid: *bool,
) i32 {
    assert(fd >= 0);
    assert(fd <= 2147483647);
    assert(saved.len >= 72);
    assert(mode <= 3);
    switch (platform.os) {
        .linux => {
            return platform_linux.terminal_set_mode(@intCast(fd), mode, saved, saved_valid);
        },
        .macos => {
            return platform_macos.terminal_set_mode(
                platform.imports,
                @intCast(fd),
                mode,
                saved,
                saved_valid,
            );
        },
        .windows => {
            const handle = handle_of_fd(platform, fd);
            return platform_windows.terminal_set_mode(
                platform.imports,
                handle,
                mode,
                saved,
                saved_valid,
            );
        },
    }
}

//
// Fills `out` with the status of descriptor `fd`, for node:tty's handle
// creation. On Windows only the three standard streams can answer, through
// the handle the platform holds for each, because the runtime holds no
// table from a descriptor past those to its handle; a descriptor past
// those, or a standard stream with no handle, gives the invalid handle
// error. Returns zero, or the error number file_stat_fd gives.
//
pub fn fd_stat(platform: *const Platform, fd: i64, out: *FileStat) i32 {
    assert(fd >= 0);
    assert(fd <= 2147483647);
    out.* = std.mem.zeroes(FileStat);
    if (platform.os == .windows) {
        const handle = handle_of_fd(platform, fd);
        if (handle == 0 or handle == platform_windows.invalid_handle) {
            return platform_windows.error_invalid_handle;
        }
        return platform_windows.__file_stat_handle(platform.imports, handle, out);
    }
    return file_stat_fd(platform, fd, out);
}

//
// Reads up to buffer.len bytes from descriptor `fd` into `buffer` and
// writes how many were read to `out_count`, zero at the end of the input,
// for node:tty's stream read. On Windows only the three standard streams
// can answer, through the handle the platform holds for each. Returns
// zero, or the error number file_read gives.
//
pub fn fd_read(
    platform: *const Platform,
    fd: i64,
    buffer: []u8,
    out_count: *u32,
) i32 {
    assert(fd >= 0);
    assert(fd <= 2147483647);
    assert(buffer.len < (1 << 32));
    out_count.* = 0;
    if (platform.os == .windows) {
        const handle = handle_of_fd(platform, fd);
        if (handle == 0 or handle == platform_windows.invalid_handle) {
            return platform_windows.error_invalid_handle;
        }
        const handle_fd: i64 = @bitCast(handle);
        return platform_windows.file_read(platform.imports, handle_fd, buffer, -1, out_count);
    }
    return file_read(platform, fd, buffer, -1, out_count);
}

//
// A read of a descriptor that the event loop waits for, as libuv reads a pipe or a terminal: the
// program goes on while nothing has arrived. On Windows a thread of its own makes the read,
// since a console or an anonymous pipe has nothing to wait on.
//
pub const WaitingRead = struct {
    //
    // The descriptor.
    //
    fd: i64,

    //
    // Whether the read has finished.
    //
    done: bool,

    //
    // The error number of a read that failed, as fd_read gives it, or zero.
    //
    failed: i32,

    //
    // The number of bytes read into `buffer`, zero at the end of the input.
    //
    count: u32,

    //
    // The handle of the thread that reads on Windows, or zero when none does.
    //
    thread: u64,

    //
    // The platform the thread reads through.
    //
    platform: *const Platform,

    //
    // The bytes read, as many at a time as libuv asks for.
    //
    buffer: [65536]u8,
};

//
// Starts a waiting read of `fd`. The read must stay where it is in memory until it finishes.
//
pub fn start_waiting_read(platform: *const Platform, fd: i64, read: *WaitingRead) void {
    assert(fd >= 0);
    read.platform = platform;
    read.fd = fd;
    read.done = false;
    read.failed = 0;
    read.count = 0;
    read.thread = 0;
    if (platform.os == .windows) {
        platform_windows.start_read_thread(read);
    }
}

//
// Calls off a read that has not finished, so that nothing writes into `read` any more and its
// memory can be freed. Only Windows makes the read before its bytes have come, on a thread.
//
pub fn cancel_waiting_read(platform: *const Platform, read: *WaitingRead) void {
    if (platform.os == .windows and read.thread != 0) {
        platform_windows.cancel_read_thread(platform.imports, read);
    }
}

//
// Waits until one of `reads` finishes, or for `timeout_milliseconds`, or for as long as it takes
// when that is -1, and sets `done` in each one that finished. A signal can end the wait early.
//
pub fn wait_for_reads(platform: *const Platform, reads: []const *WaitingRead, timeout_milliseconds: i32) void {
    assert(reads.len > 0);
    assert(timeout_milliseconds >= -1);
    if (platform.os == .windows) {
        return platform_windows.wait_for_read_threads(platform.imports, reads, timeout_milliseconds);
    }
    var ready: [64]bool = @splat(false);
    const count = @min(reads.len, ready.len);
    if (platform.os == .macos) {
        platform_macos.wait_for_descriptors(platform.imports, reads[0..count], ready[0..count], timeout_milliseconds);
    } else {
        platform_linux.wait_for_descriptors(reads[0..count], ready[0..count], timeout_milliseconds);
    }
    for (reads[0..count], ready[0..count]) |read, is_ready| {
        if (!is_ready) {
            continue;
        }
        read.failed = fd_read(platform, read.fd, &read.buffer, &read.count);
        // A descriptor another program made non-blocking can have nothing after all.
        const again: i32 = if (platform.os == .macos) 35 else 11;
        read.done = read.failed != again;
    }
}

//
// Writes up to bytes.len bytes of `bytes` to descriptor `fd` and writes
// how many were written to `out_count`, which can be fewer than
// bytes.len, for node:tty's stream write. On Windows only the three
// standard streams can answer, through the handle the platform holds for
// each. Returns zero, or the error number file_write gives.
//
pub fn fd_write(
    platform: *const Platform,
    fd: i64,
    bytes: []const u8,
    out_count: *u32,
) i32 {
    assert(fd >= 0);
    assert(fd <= 2147483647);
    assert(bytes.len < (1 << 32));
    out_count.* = 0;
    if (platform.os == .windows) {
        const handle = handle_of_fd(platform, fd);
        if (handle == 0 or handle == platform_windows.invalid_handle) {
            return platform_windows.error_invalid_handle;
        }
        const handle_fd: i64 = @bitCast(handle);
        return platform_windows.file_write(platform.imports, handle_fd, bytes, -1, out_count);
    }
    return file_write(platform, fd, bytes, -1, out_count);
}

//
// Installs the handler that records signal `signal` for the event loop, replacing the
// system's default action for it, so process.on('SIGINT') and its kin can hear it.
// Returns whether the handler was installed. Installing the same signal again replaces
// the handler with the same one and succeeds. SIGKILL, 9, and SIGSTOP, 19 on Linux and
// 17 on macOS, cannot be caught and return false, as the system refuses them. On Windows
// only SIGINT, 2, and SIGBREAK, 21, can be heard, through SetConsoleCtrlHandler for the
// console's Ctrl+C and Ctrl+Break; any other signal returns false. The handler only sets
// the signal's bit in pending_signal_mask; the event loop takes the mask and calls the
// runtime's signal hook once per signal, so a signal is delivered between callbacks,
// never inside one, and two arrivals of one signal before the loop takes the mask are
// delivered once.
//
pub fn install_signal_handler(platform: *const Platform, signal: u32) bool {
    assert(signal > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.install_signal_handler(signal);
        },
        .macos => {
            return platform_macos.install_signal_handler(platform.imports, signal);
        },
        .windows => {
            return platform_windows.install_signal_handler(platform.imports, signal);
        },
    }
}

//
// Ignores SIGPIPE, 13, and SIGXFSZ, 25, as node's PlatformInit does when a program starts, so a
// write to a pipe whose other end is closed fails with EPIPE and a write past the file size
// limit with EFBIG, where the signal would have ended the program. Windows has neither signal.
//
pub fn ignore_write_signals(platform: *const Platform) void {
    for ([_]u32{ 13, 25 }) |signal| {
        switch (platform.os) {
            .linux => platform_linux.set_signal_ignored(signal, true),
            .macos => platform_macos.set_signal_ignored(platform.imports, signal, true),
            .windows => {},
        }
    }
}

//
// Returns the mask of signals that have arrived since the last call, one bit per signal
// number, and clears it. The event loop calls it each turn and calls the runtime's
// signal hook once for each bit set.
//
pub fn take_pending_signals(platform: *const Platform) u64 {
    _ = platform;
    return pending_signal_mask.swap(0, .seq_cst);
}

//
// The file functions below give node:fs its access to files and directories. Each one
// returns zero when the operating system did the work, or the positive system error
// number that stopped it: an errno on Linux and macOS and a Windows error code on
// Windows, so node:fs can throw the error node throws. A path is UTF-8 bytes without a
// zero byte, copied into a bounded buffer; a path of file_path_buffer_length bytes or
// longer, or one holding a zero byte, fails without reaching the operating system. A
// descriptor is the operating system's file descriptor on Linux and macOS and the file
// handle as an integer on Windows, except for a Windows directory, whose descriptor is
// a value the Windows platform code makes up to name the directory it keeps the path of,
// because FindFirstFileW reads a directory by its path and not by a handle. An out
// parameter is set to zero, or false, before the work starts, so it holds no value from
// an earlier call when the call fails; file_read_directory also sets its entry the same
// way. One read or write moves at most 0x7ffff000 bytes, the most one Linux call moves,
// so a longer buffer is moved over more than one call by the caller.
//

//
// Opens the file or directory at `path` with the file_open flags and the permission
// bits `mode` for a file it creates, and writes the descriptor to `out_fd`.
// file_open_exclusive needs file_open_create with it, and a flag bit outside the
// file_open bits is an error, as is opening for neither reading nor writing. The mode is
// cut to the low twelve bits and the operating system's creation mask applies to it on
// Linux and macOS; on Windows a mode without the owner write bit makes a created file
// read-only. Opening a directory for reading works on every operating system, and the
// descriptor is the one file_read_directory reads. With file_open_nofollow a symbolic
// link is refused: Linux and macOS report ELOOP and Windows reports access denied,
// because Windows has no error number for a link it was told not to follow.
//
pub fn file_open(
    platform: *const Platform,
    path: []const u8,
    flags: u32,
    mode: u32,
    out_fd: *i64,
) i32 {
    assert(path.len < (1 << 32));
    out_fd.* = 0;
    switch (platform.os) {
        .linux => {
            return platform_linux.file_open(path, flags, mode, out_fd);
        },
        .macos => {
            return platform_macos.file_open(platform.imports, path, flags, mode, out_fd);
        },
        .windows => {
            return platform_windows.file_open(platform.imports, path, flags, mode, out_fd);
        },
    }
}

//
// Closes the descriptor `fd` file_open returned. A directory descriptor gives back the
// directory reading state the platform code kept for it.
//
pub fn file_close(platform: *const Platform, fd: i64) i32 {
    assert(fd != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_close(fd);
        },
        .macos => {
            return platform_macos.file_close(platform.imports, fd);
        },
        .windows => {
            return platform_windows.file_close(platform.imports, fd);
        },
    }
}

//
// Reads up to buffer.len bytes from `fd` into `buffer` and writes how many were read to
// `out_count`, zero at the end of the file. A position of -1 reads at the descriptor's
// own offset and moves it; any other position reads at that byte offset and leaves the
// descriptor's offset where it was. A position below -1 is an error.
//
pub fn file_read(
    platform: *const Platform,
    fd: i64,
    buffer: []u8,
    position: i64,
    out_count: *u32,
) i32 {
    assert(buffer.len < (1 << 32));
    out_count.* = 0;
    switch (platform.os) {
        .linux => {
            return platform_linux.file_read(fd, buffer, position, out_count);
        },
        .macos => {
            return platform_macos.file_read(platform.imports, fd, buffer, position, out_count);
        },
        .windows => {
            return platform_windows.file_read(platform.imports, fd, buffer, position, out_count);
        },
    }
}

//
// Writes up to bytes.len bytes of `bytes` to `fd` and writes how many were written to
// `out_count`, which can be fewer than bytes.len. A position of -1 writes at the
// descriptor's own offset and moves it, or at the end of the file when the descriptor
// was opened for appending; any other position writes at that byte offset and leaves
// the descriptor's offset where it was, except that an appending descriptor writes at
// the end whatever position it is given, as POSIX defines it. A position below -1 is an
// error.
//
pub fn file_write(
    platform: *const Platform,
    fd: i64,
    bytes: []const u8,
    position: i64,
    out_count: *u32,
) i32 {
    assert(bytes.len < (1 << 32));
    out_count.* = 0;
    switch (platform.os) {
        .linux => {
            return platform_linux.file_write(fd, bytes, position, out_count);
        },
        .macos => {
            return platform_macos.file_write(platform.imports, fd, bytes, position, out_count);
        },
        .windows => {
            return platform_windows.file_write(platform.imports, fd, bytes, position, out_count);
        },
    }
}

//
// Fills `out` with the status of the file at `path`, following a symbolic link at the
// end of the path when `follow` is set and reporting the link itself when it is not.
//
pub fn file_stat_path(
    platform: *const Platform,
    path: []const u8,
    follow: bool,
    out: *FileStat,
) i32 {
    assert(path.len < (1 << 32));
    out.* = std.mem.zeroes(FileStat);
    switch (platform.os) {
        .linux => {
            return platform_linux.file_stat_path(path, follow, out);
        },
        .macos => {
            return platform_macos.file_stat_path(platform.imports, path, follow, out);
        },
        .windows => {
            return platform_windows.file_stat_path(platform.imports, path, follow, out);
        },
    }
}

//
// Fills `out` with the status of the open file `fd` names.
//
pub fn file_stat_fd(platform: *const Platform, fd: i64, out: *FileStat) i32 {
    assert(fd != std.math.minInt(i64));
    out.* = std.mem.zeroes(FileStat);
    switch (platform.os) {
        .linux => {
            return platform_linux.file_stat_fd(fd, out);
        },
        .macos => {
            return platform_macos.file_stat_fd(platform.imports, fd, out);
        },
        .windows => {
            return platform_windows.file_stat_fd(platform.imports, fd, out);
        },
    }
}

//
// Checks that the file at `path` can be reached in the way `mode` names: 0 for existence,
// 4 for reading, 2 for writing and 1 for executing, the F_OK, R_OK, W_OK and X_OK values
// node:fs passes. On Windows the check reads the file attributes: existence always, the
// read-only attribute refuses writing, and reading and executing are not refused for a
// file that exists, because Windows keeps no permission bits to check them against.
//
pub fn file_access(platform: *const Platform, path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_access(path, mode);
        },
        .macos => {
            return platform_macos.file_access(platform.imports, path, mode);
        },
        .windows => {
            return platform_windows.file_access(platform.imports, path, mode);
        },
    }
}

//
// Makes the directory at `path` with the permission bits `mode`, cut to the low twelve
// bits, with the creation mask applied on Linux and macOS. Windows ignores the mode.
//
pub fn file_mkdir(platform: *const Platform, path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_mkdir(path, mode);
        },
        .macos => {
            return platform_macos.file_mkdir(platform.imports, path, mode);
        },
        .windows => {
            return platform_windows.file_mkdir(platform.imports, path, mode);
        },
    }
}

//
// Removes the empty directory at `path`.
//
pub fn file_rmdir(platform: *const Platform, path: []const u8) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_rmdir(path);
        },
        .macos => {
            return platform_macos.file_rmdir(platform.imports, path);
        },
        .windows => {
            return platform_windows.file_rmdir(platform.imports, path);
        },
    }
}

//
// Removes the file or symbolic link at `path`. Removing a directory this way is an
// error on every operating system.
//
pub fn file_unlink(platform: *const Platform, path: []const u8) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_unlink(path);
        },
        .macos => {
            return platform_macos.file_unlink(platform.imports, path);
        },
        .windows => {
            return platform_windows.file_unlink(platform.imports, path);
        },
    }
}

//
// Renames the file or directory at `old_path` to `new_path`, replacing a file already
// there. On Windows the rename can cross volumes, by copying, and replacing a directory
// is refused where POSIX replaces an empty one.
//
pub fn file_rename(platform: *const Platform, old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_rename(old_path, new_path);
        },
        .macos => {
            return platform_macos.file_rename(platform.imports, old_path, new_path);
        },
        .windows => {
            return platform_windows.file_rename(platform.imports, old_path, new_path);
        },
    }
}

//
// Makes `new_path` another name for the file at `old_path`, a hard link.
//
pub fn file_link(platform: *const Platform, old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_link(old_path, new_path);
        },
        .macos => {
            return platform_macos.file_link(platform.imports, old_path, new_path);
        },
        .windows => {
            return platform_windows.file_link(platform.imports, old_path, new_path);
        },
    }
}

//
// Makes the symbolic link at `path` pointing at `target`, which is stored as written and
// need not exist. `is_directory` matters on Windows only, where a link to a directory is
// made differently from a link to a file; Linux and macOS ignore it.
//
pub fn file_symlink(
    platform: *const Platform,
    target: []const u8,
    path: []const u8,
    is_directory: bool,
) i32 {
    assert(target.len < (1 << 32));
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_symlink(target, path, is_directory);
        },
        .macos => {
            return platform_macos.file_symlink(platform.imports, target, path, is_directory);
        },
        .windows => {
            return platform_windows.file_symlink(platform.imports, target, path, is_directory);
        },
    }
}

//
// Writes the target of the symbolic link at `path` into `buffer`, without a zero byte,
// and its length in bytes to `out_length`. When the target does not fit, the call fails
// with the range error, ERANGE on Linux and macOS and the file name too long error on
// Windows, and out_length holds the length the target needs.
//
pub fn file_readlink(
    platform: *const Platform,
    path: []const u8,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    out_length.* = 0;
    switch (platform.os) {
        .linux => {
            return platform_linux.file_readlink(path, buffer, out_length);
        },
        .macos => {
            return platform_macos.file_readlink(platform.imports, path, buffer, out_length);
        },
        .windows => {
            return platform_windows.file_readlink(platform.imports, path, buffer, out_length);
        },
    }
}

//
// Writes the resolved absolute path of `path`, with every symbolic link followed, into
// `buffer`, without a zero byte, and its length in bytes to `out_length`. When the
// resolved path does not fit, the call fails as file_readlink fails and out_length
// holds the length it needs. On Windows the resolved path is in the form Windows
// reports, with backslashes and no long-path prefix.
//
pub fn file_realpath(
    platform: *const Platform,
    path: []const u8,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    out_length.* = 0;
    switch (platform.os) {
        .linux => {
            return platform_linux.file_realpath(path, buffer, out_length);
        },
        .macos => {
            return platform_macos.file_realpath(platform.imports, path, buffer, out_length);
        },
        .windows => {
            return platform_windows.file_realpath(platform.imports, path, buffer, out_length);
        },
    }
}

//
// Sets the permission bits of the file at `path` to the low twelve bits of `mode`,
// following a symbolic link at the end of the path when `follow` is set. Without
// following, Linux has no call that sets a link's own bits and reports ENOSYS, as node
// does for lchmod there; macOS sets them with fchmodat. On Windows the owner write bit
// sets or clears the read-only attribute and the other bits are dropped, and setting a
// link's own bits is the not supported error, 50, as node reports lchmod there.
//
pub fn file_chmod(platform: *const Platform, path: []const u8, mode: u32, follow: bool) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_chmod(path, mode, follow);
        },
        .macos => {
            return platform_macos.file_chmod(platform.imports, path, mode, follow);
        },
        .windows => {
            return platform_windows.file_chmod(platform.imports, path, mode, follow);
        },
    }
}

//
// Sets the permission bits of the open file `fd` names, as file_chmod sets them by
// path.
//
pub fn file_fchmod(platform: *const Platform, fd: i64, mode: u32) i32 {
    assert(fd != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_fchmod(fd, mode);
        },
        .macos => {
            return platform_macos.file_fchmod(platform.imports, fd, mode);
        },
        .windows => {
            return platform_windows.file_fchmod(platform.imports, fd, mode);
        },
    }
}

//
// Sets the owner of the file at `path` to user `uid` and group `gid`, following a
// symbolic link at the end of the path when `follow` is set. A value of -1 leaves that
// owner as it is. Windows has no user or group ids to set and reports the not supported
// error, 50.
//
pub fn file_chown(
    platform: *const Platform,
    path: []const u8,
    uid: i64,
    gid: i64,
    follow: bool,
) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_chown(path, uid, gid, follow);
        },
        .macos => {
            return platform_macos.file_chown(platform.imports, path, uid, gid, follow);
        },
        .windows => {
            return platform_windows.file_chown(platform.imports, path, uid, gid, follow);
        },
    }
}

//
// Sets the owner of the open file `fd` names, as file_chown sets it by path.
//
pub fn file_fchown(platform: *const Platform, fd: i64, uid: i64, gid: i64) i32 {
    assert(fd != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_fchown(fd, uid, gid);
        },
        .macos => {
            return platform_macos.file_fchown(platform.imports, fd, uid, gid);
        },
        .windows => {
            return platform_windows.file_fchown(platform.imports, fd, uid, gid);
        },
    }
}

//
// Cuts the file at `path` to `length` bytes, or extends it with zero bytes to that
// length. A negative length is an error.
//
pub fn file_truncate_path(platform: *const Platform, path: []const u8, length: i64) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_truncate_path(path, length);
        },
        .macos => {
            return platform_macos.file_truncate_path(platform.imports, path, length);
        },
        .windows => {
            return platform_windows.file_truncate_path(platform.imports, path, length);
        },
    }
}

//
// Cuts the open file `fd` names to `length` bytes, or extends it with zero bytes to
// that length. A negative length is an error.
//
pub fn file_ftruncate(platform: *const Platform, fd: i64, length: i64) i32 {
    assert(fd != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_ftruncate(fd, length);
        },
        .macos => {
            return platform_macos.file_ftruncate(platform.imports, fd, length);
        },
        .windows => {
            return platform_windows.file_ftruncate(platform.imports, fd, length);
        },
    }
}

//
// Sets the access and modification times of the file at `path` to `atime_ns` and
// `mtime_ns`, nanoseconds since the epoch, following a symbolic link at the end of the
// path when `follow` is set. The caller passes the times it wants; there is no value
// that means the current time or leaves a time as it is. Windows keeps times in
// 100-nanosecond units from 1601, so a time before then is cut to the first unit it
// holds and the nanoseconds are rounded down to its unit.
//
pub fn file_utimes(
    platform: *const Platform,
    path: []const u8,
    atime_ns: i64,
    mtime_ns: i64,
    follow: bool,
) i32 {
    assert(path.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_utimes(path, atime_ns, mtime_ns, follow);
        },
        .macos => {
            return platform_macos.file_utimes(platform.imports, path, atime_ns, mtime_ns, follow);
        },
        .windows => {
            return platform_windows.file_utimes(platform.imports, path, atime_ns, mtime_ns, follow);
        },
    }
}

//
// Sets the access and modification times of the open file `fd` names, as file_utimes
// sets them by path.
//
pub fn file_futimes(platform: *const Platform, fd: i64, atime_ns: i64, mtime_ns: i64) i32 {
    assert(fd != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_futimes(fd, atime_ns, mtime_ns);
        },
        .macos => {
            return platform_macos.file_futimes(platform.imports, fd, atime_ns, mtime_ns);
        },
        .windows => {
            return platform_windows.file_futimes(platform.imports, fd, atime_ns, mtime_ns);
        },
    }
}

//
// Writes the data of the open file `fd` names through to the device. With `data_only`
// set, only the data and the metadata the data needs are written through, where the
// operating system separates the two; Windows writes both through either way.
//
pub fn file_fsync(platform: *const Platform, fd: i64, data_only: bool) i32 {
    assert(fd != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.file_fsync(fd, data_only);
        },
        .macos => {
            return platform_macos.file_fsync(platform.imports, fd, data_only);
        },
        .windows => {
            return platform_windows.file_fsync(platform.imports, fd, data_only);
        },
    }
}

//
// Reads one entry of the directory `fd` names, which file_open opened with
// file_open_directory, skipping the "." and ".." entries. The entry name goes into
// `name_buffer` and `out_entry` holds its length and type, as DirectoryEntry describes.
// At the end of the directory `out_done` is set and no entry is returned; calling again
// reports the end again. The reading state is kept by the platform code against the
// descriptor, because this interface passes no state of its own, and file_close gives
// it back.
//
pub fn file_read_directory(
    platform: *const Platform,
    fd: i64,
    name_buffer: []u8,
    out_entry: *DirectoryEntry,
    out_done: *bool,
) i32 {
    assert(fd != std.math.minInt(i64));
    assert(name_buffer.len < (1 << 32));
    out_entry.* = .{
        .name_length = 0,
        .type_mode = 0,
    };
    out_done.* = false;
    switch (platform.os) {
        .linux => {
            return platform_linux.file_read_directory(fd, name_buffer, out_entry, out_done);
        },
        .macos => {
            return platform_macos.file_read_directory(
                platform.imports,
                fd,
                name_buffer,
                out_entry,
                out_done,
            );
        },
        .windows => {
            return platform_windows.file_read_directory(
                platform.imports,
                fd,
                name_buffer,
                out_entry,
                out_done,
            );
        },
    }
}

//
// Fills `out` with the status of the file system the file at `path` is on.
//
pub fn file_statfs(platform: *const Platform, path: []const u8, out: *StatFs) i32 {
    assert(path.len < (1 << 32));
    out.* = std.mem.zeroes(StatFs);
    switch (platform.os) {
        .linux => {
            return platform_linux.file_statfs(path, out);
        },
        .macos => {
            return platform_macos.file_statfs(platform.imports, path, out);
        },
        .windows => {
            return platform_windows.file_statfs(platform.imports, path, out);
        },
    }
}

//
// Sends `query` as one UDP datagram to the DNS server at the numeric address `server`
// and `port`, waits up to `timeout_milliseconds` for one response datagram from that
// server at that port, writes the response into `response` and returns its byte count,
// which is at most response.len and at most 65535. A response longer than `response` is
// cut to response.len on Linux and macOS and is the message-too-long error below on
// Windows, so the caller gives a buffer that holds the largest response it accepts. A
// datagram from another address or port does not end the wait. The wait is measured on
// the monotonic clock from just before the query is sent, and a timeout of zero checks
// once without waiting. The socket is closed before every return.
//
// The return value is -1 when no response from the server arrived within the timeout,
// including the case where the system reports the port unreachable, which each system
// is made to treat as no response yet rather than an error, so the three systems agree.
// Every other negative return is the negative of an error number: the errno on Linux and
// macOS, and on Windows the errno number the Winsock error maps to in
// platform-windows.zig, with a Winsock error that has no mapping returned as the
// negative of its own code. The one exception is EPERM, errno 1 on Linux and macOS,
// which is reported as -13, the access denied error, so -1 means only the timeout.
// Server text parse_dns_server_address refuses, an empty
// `query` and an empty `response` return -22, the invalid argument error, on every
// system, without sending anything. A query too long for one datagram returns the
// message-too-long error of the system.
//
pub fn dns_exchange(
    platform: *const Platform,
    server: []const u8,
    port: u16,
    query: []const u8,
    response: []u8,
    timeout_milliseconds: u32,
) i64 {
    assert(server.len < (1 << 32));
    assert(query.len < (1 << 32));
    assert(response.len < (1 << 32));
    if (query.len == 0 or response.len == 0) {
        return -22;
    }
    const address = parse_dns_server_address(server) orelse return -22;
    switch (platform.os) {
        .linux => {
            return platform_linux.dns_exchange(
                &address,
                port,
                query,
                response,
                timeout_milliseconds,
            );
        },
        .macos => {
            return platform_macos.dns_exchange(
                platform.imports,
                &address,
                port,
                query,
                response,
                timeout_milliseconds,
            );
        },
        .windows => {
            return platform_windows.dns_exchange(
                platform.imports,
                &address,
                port,
                query,
                response,
                timeout_milliseconds,
            );
        },
    }
}

//
// The child process functions below give node:child_process its access to starting a
// program, waiting for it and setting its pipes to nonblocking reads and writes. Each
// one returns zero when the operating system did the work, or the positive system error
// number that stopped it: an errno on Linux and macOS and a Windows error code on
// Windows, so node:child_process can throw the error node throws. child_wait also
// returns one, which is not an error number here, when a nonblocking wait finds the
// child still running.
//

//
// How one standard stream, or one extra descriptor, of a child process is set up: pipe
// makes a pipe whose parent end child_spawn returns, inherit gives the child this
// process's descriptor of the same index, ignore connects the child to the null device
// and descriptor duplicates the descriptor the caller names onto the index.
//
pub const ChildStdioKind = enum {
    pipe,
    inherit,
    ignore,
    descriptor,
};

//
// One entry of a child process's standard streams, at the index it has in the stdio
// list of ChildRequest: index zero is the child's standard input, one its standard
// output, two its standard error and higher indexes are extra descriptors.
//
pub const ChildStdio = struct {
    //
    // How the child's descriptor at this index is set up.
    //
    kind: ChildStdioKind,

    //
    // The descriptor to duplicate onto this index when kind is descriptor: a file
    // descriptor on Linux and macOS and a handle value, as file_open returned it, on
    // Windows. Unused for the other kinds.
    //
    descriptor: i64 = -1,
};

//
// The most standard stream entries a child process can be given. Sixty-four covers
// the three standard streams and sixty-one extra descriptors, which is past what
// node:child_process programs pass in practice, and keeps the spawned record a fixed
// size. Node itself sets no limit; past sixty-four node:child_process refuses the
// stdio option, as docs/child-process.md records.
//
pub const child_stdio_max: u32 = 64;

//
// What child_spawn is asked to start: the program, its arguments, its environment, its
// working directory and its standard streams, with the detached, user id, group id and
// window options node:child_process passes.
//
pub const ChildRequest = struct {
    //
    // The program to run. A name holding a slash is run as written; a name without one
    // is looked up in the PATH of the environment below, or of this process when the
    // environment is inherited, as execvp looks it up on Linux and macOS and as
    // CreateProcess and the PATH search do on Windows.
    //
    file: []const u8,

    //
    // The arguments, with arguments[0] as the name the program is told it was run
    // under, usually file itself. An empty list runs the program with file as its only
    // argument.
    //
    arguments: []const []const u8,

    //
    // The environment entries, each "NAME=value", or null to inherit this process's
    // environment, including changes set_environment made.
    //
    environment: ?[]const []const u8,

    //
    // The working directory to start the child in, or null for this process's working
    // directory.
    //
    cwd: ?[]const u8,

    //
    // How each of the child's descriptors is set up, at most child_stdio_max entries.
    // Indexes past the list are left as this process has them on Linux and macOS; on
    // Windows the standard handles past the list are inherited.
    //
    stdio: []const ChildStdio,

    //
    // Whether the child is detached: a new session and process group on Linux and
    // macOS, and a new process group with no console on Windows.
    //
    detached: bool = false,

    //
    // The user id to run the child as, or null to keep this process's. Windows has no
    // user ids to set and ignores it, as node does there.
    //
    uid: ?u32 = null,

    //
    // The group id to run the child as, or null to keep this process's. Windows
    // ignores it, as it ignores uid.
    //
    gid: ?u32 = null,

    //
    // Whether the child's console window is hidden on Windows. Linux and macOS ignore
    // it, as they have no console window to hide.
    //
    windows_hide: bool = false,

    //
    // Whether the arguments are written to the Windows command line as given, without
    // the quoting the C runtime reader undoes, as node's windowsVerbatimArguments
    // option asks. Linux and macOS ignore it, as they take arguments directly.
    //
    windows_verbatim_arguments: bool = false,
};

//
// What child_spawn made: the child's process id and the parent end of each pipe the
// request asked for. A descriptor entry is -1 where no pipe was asked for at that
// index. The parent ends are read and written with file_read and file_write and closed
// with file_close: index zero is a write end, indexes one and two are read ends and a
// higher index is a socket end that can be read and written on Linux and macOS and a
// pipe read end on Windows, whose anonymous pipes run one way.
//
pub const ChildSpawned = struct {
    //
    // The child's process id, or zero when child_spawn failed.
    //
    pid: i64,

    //
    // The parent end of the pipe at each stdio index, or -1 where the request asked
    // for no pipe at that index.
    //
    descriptors: [64]i64,
};

//
// How a child process ended, as child_wait reports it: exited with an exit code, or
// ended by a signal. On Windows a child always exits with a code and the signal is
// zero, because Windows has no signals to end a process with.
//
pub const ChildExit = struct {
    //
    // Whether the child exited with a code, rather than ending by a signal.
    //
    exited: bool,

    //
    // The exit code when exited is set, and zero when it is not.
    //
    code: i32,

    //
    // The signal that ended the child when exited is not set, and zero when it is.
    //
    signal: u32,
};

//
// Returns whether `request` is one child_spawn can act on: a file name, arguments,
// environment entries and a working directory with no zero byte in them, at most
// child_stdio_max stdio entries and a descriptor in range for each descriptor entry.
// The counts and lengths are bounded so the packed form child_spawn builds has a fixed
// largest size; a request past a bound is refused with the invalid argument error
// rather than cut short.
//
pub fn __child_request_valid(request: *const ChildRequest) bool {
    assert(request.file.len < (1 << 32));
    assert(request.stdio.len < (1 << 32));
    if (request.file.len == 0 or request.file.len > 65536) {
        return false;
    }
    if (std.mem.indexOfScalar(u8, request.file, 0) != null) {
        return false;
    }
    if (request.arguments.len > 8192) {
        return false;
    }
    for (request.arguments) |argument| {
        if (argument.len > 1024 * 1024) {
            return false;
        }
        if (std.mem.indexOfScalar(u8, argument, 0) != null) {
            return false;
        }
    }
    if (request.environment) |entries| {
        if (entries.len > 8192) {
            return false;
        }
        for (entries) |entry| {
            if (entry.len > 1024 * 1024) {
                return false;
            }
            if (std.mem.indexOfScalar(u8, entry, 0) != null) {
                return false;
            }
        }
    }
    if (request.cwd) |cwd| {
        if (cwd.len == 0 or cwd.len >= file_path_buffer_length) {
            return false;
        }
        if (std.mem.indexOfScalar(u8, cwd, 0) != null) {
            return false;
        }
    }
    if (request.stdio.len > child_stdio_max) {
        return false;
    }
    for (request.stdio) |entry| {
        if (entry.kind == .descriptor) {
            if (entry.descriptor < 0 or entry.descriptor >= (1 << 31)) {
                return false;
            }
        }
    }
    return true;
}

//
// Returns how many arguments the child is run with: the request's arguments, or one,
// the file name, when the request lists none.
//
pub fn __child_argument_count(request: *const ChildRequest) u32 {
    assert(request.arguments.len <= 8192);
    if (request.arguments.len == 0) {
        return 1;
    }
    const count: u32 = @intCast(request.arguments.len);
    assert(count >= 1);
    return count;
}

//
// Returns argument `index` of the child, which is the file name when the request lists
// no arguments, as __child_argument_count describes.
//
pub fn __child_argument_at(request: *const ChildRequest, index: u32) []const u8 {
    assert(index < __child_argument_count(request));
    if (request.arguments.len == 0) {
        assert(index == 0);
        return request.file;
    }
    return request.arguments[index];
}

//
// Returns the value of the first PATH entry of `entries`, the environment the child is
// given, or null when no entry sets PATH. The name must match in full, so a PATHX
// entry does not count.
//
pub fn __child_path_value(entries: []const []const u8) ?[]const u8 {
    assert(entries.len <= 8192);
    for (entries) |entry| {
        if (entry.len >= 5) {
            if (std.mem.eql(u8, entry[0..5], "PATH=")) {
                return entry[5..];
            }
        }
    }
    return null;
}

//
// Returns how many candidate paths the file lookup tries for `file` with the PATH value
// `path_value`: one when the file name holds a slash or PATH is not set to a list the
// lookup walks, and otherwise one for each colon-separated element of PATH, an empty
// PATH counting as one empty element. When PATH is not set at all the lookup walks the
// default list execvp uses, "/bin:/usr/bin", which is two candidates.
//
pub fn __child_candidate_count(file: []const u8, path_value: ?[]const u8) u32 {
    assert(file.len > 0);
    if (std.mem.indexOfScalar(u8, file, '/') != null) {
        return 1;
    }
    const path = path_value orelse "/bin:/usr/bin";
    if (path.len == 0) {
        return 1;
    }
    var count: u32 = 1;
    for (path) |character| {
        if (character == ':') {
            count += 1;
        }
    }
    assert(count >= 1);
    assert(count <= path.len + 1);
    return count;
}

//
// Writes candidate `index` of the file lookup for `file` with the PATH value
// `path_value` into `buffer`, with a zero byte after it, and returns it without the
// zero byte, or returns null when the index is past the last candidate or the
// candidate does not fit. A file name holding a slash is its own only candidate. An
// empty PATH element names the working directory, so the candidate is the file name
// itself; any other element is joined to the file name with a slash. PATH not set at
// all walks "/bin:/usr/bin", the default list execvp uses.
//
pub fn __child_candidate(
    file: []const u8,
    path_value: ?[]const u8,
    index: u32,
    buffer: []u8,
) ?[]u8 {
    assert(file.len > 0);
    assert(buffer.len > 0);
    if (std.mem.indexOfScalar(u8, file, '/') != null) {
        if (index != 0) {
            return null;
        }
        if (file.len >= buffer.len) {
            return null;
        }
        @memcpy(buffer[0..file.len], file);
        buffer[file.len] = 0;
        assert(buffer[file.len] == 0);
        return buffer[0..file.len];
    }
    const path = path_value orelse "/bin:/usr/bin";
    var element_start: u32 = 0;
    var element_index: u32 = 0;
    while (true) {
        var element_end: u32 = element_start;
        while (element_end < path.len and path[element_end] != ':') {
            element_end += 1;
        }
        if (element_index == index) {
            const element = path[element_start..element_end];
            var length: u32 = @intCast(file.len);
            if (element.len > 0) {
                length += @as(u32, @intCast(element.len)) + 1;
            }
            if (length >= buffer.len) {
                return null;
            }
            var written: u32 = 0;
            if (element.len > 0) {
                @memcpy(buffer[0..element.len], element);
                written = @intCast(element.len);
                buffer[written] = '/';
                written += 1;
            }
            @memcpy(buffer[written..][0..file.len], file);
            written += @intCast(file.len);
            buffer[written] = 0;
            assert(written == length);
            assert(buffer[written] == 0);
            return buffer[0..written];
        }
        if (element_end >= path.len) {
            return null;
        }
        element_start = element_end + 1;
        element_index += 1;
        assert(element_index <= path.len + 1);
    }
}

//
// Returns the size of buffer every candidate path of the lookup for `file` fits in,
// with its zero byte: the longest PATH element, a slash, the file name and the zero
// byte, or the file name and its zero byte when the name holds a slash.
//
pub fn __child_candidate_capacity(file: []const u8, path_value: ?[]const u8) u32 {
    assert(file.len > 0);
    assert(file.len <= 65536);
    if (std.mem.indexOfScalar(u8, file, '/') != null) {
        return @as(u32, @intCast(file.len)) + 1;
    }
    const path = path_value orelse "/bin:/usr/bin";
    var longest: u32 = 0;
    var element_start: u32 = 0;
    while (true) {
        var element_end: u32 = element_start;
        while (element_end < path.len and path[element_end] != ':') {
            element_end += 1;
        }
        const element_length = element_end - element_start;
        if (element_length > longest) {
            longest = element_length;
        }
        if (element_end >= path.len) {
            break;
        }
        element_start = element_end + 1;
    }
    const capacity = longest + @as(u32, @intCast(file.len)) + 2;
    assert(capacity > file.len);
    return capacity;
}

//
// The packed form of a child request the Linux and macOS code builds in mapped memory
// before forking, so the child between fork and exec only reads pointers: the file
// name, the argument table, the table for running a script the kernel refuses with
// ENOEXEC through /bin/sh, the environment table, the working directory, the PATH
// value inside the packed environment and the buffer the candidate path is written
// into. Every string is zero-terminated and every table ends with a null pointer, as
// execve takes them.
//
pub const ChildPacked = struct {
    //
    // The file name, zero-terminated.
    //
    file: [*:0]const u8,

    //
    // The argument table, ended by a null pointer.
    //
    arguments: [*]const ?[*:0]const u8,

    //
    // The argument table for /bin/sh: the shell name, a place the child writes the
    // candidate path into, then arguments[1..] and a null pointer.
    //
    shell_arguments: [*]?[*:0]const u8,

    //
    // The environment table, ended by a null pointer.
    //
    environment: [*]const ?[*:0]const u8,

    //
    // The working directory, zero-terminated, or null to keep this process's.
    //
    cwd: ?[*:0]const u8,

    //
    // The PATH value inside the packed environment, or null when the environment sets
    // no PATH and the lookup walks its default list.
    //
    path_value: ?[]const u8,

    //
    // The buffer the child writes each candidate path into.
    //
    candidate: [*]u8,

    //
    // How many bytes the candidate buffer holds, zero byte included.
    //
    candidate_capacity: u32,
};

//
// Returns how many bytes __child_pack needs for `request` with the environment
// `entries` the child is given, which the caller maps and hands to __child_pack. The
// caller refuses a request whose packed form is past the size it is willing to map
// before mapping it.
//
pub fn __child_packed_length(request: *const ChildRequest, entries: []const []const u8) u64 {
    assert(__child_request_valid(request));
    assert(entries.len <= 8192);
    const child_argument_count = __child_argument_count(request);
    var length: u64 = 8;
    length += @as(u64, child_argument_count + 1) * 8;
    length += @as(u64, child_argument_count + 2) * 8;
    length += @as(u64, @intCast(entries.len + 1)) * 8;
    length += request.file.len + 1;
    var index: u32 = 0;
    while (index < child_argument_count) {
        length += __child_argument_at(request, index).len + 1;
        index += 1;
    }
    length += "/bin/sh".len + 1;
    for (entries) |entry| {
        length += entry.len + 1;
    }
    if (request.cwd) |cwd| {
        length += cwd.len + 1;
    }
    length += __child_candidate_capacity(request.file, __child_path_value(entries));
    assert(length > 0);
    return length;
}

//
// Writes the packed form of `request` with the environment `entries` into `memory`,
// which __child_packed_length sized, and fills `out` with pointers into it. The caller
// owns the memory and gives it back once the child has exec'd or reported its failure,
// which is when the parent stops reading the error pipe in the Linux and macOS code.
//
pub fn __child_pack(
    memory: []u8,
    request: *const ChildRequest,
    entries: []const []const u8,
    out: *ChildPacked,
) void {
    assert(memory.len >= __child_packed_length(request, entries));
    assert(@intFromPtr(memory.ptr) % 8 == 0);
    const child_argument_count = __child_argument_count(request);
    const arguments_table: [*]?[*:0]const u8 = @ptrCast(@alignCast(memory.ptr));
    const shell_table: [*]?[*:0]const u8 = arguments_table + child_argument_count + 1;
    const environment_table: [*]?[*:0]const u8 = shell_table + child_argument_count + 2;
    var offset: u64 = @as(u64, child_argument_count + 1 + child_argument_count + 2) * 8;
    offset += @as(u64, @intCast(entries.len + 1)) * 8;
    const file_text = __child_pack_text(memory, &offset, request.file);
    var index: u32 = 0;
    while (index < child_argument_count) {
        arguments_table[index] =
            __child_pack_text(memory, &offset, __child_argument_at(request, index));
        index += 1;
    }
    arguments_table[child_argument_count] = null;
    shell_table[0] = __child_pack_text(memory, &offset, "/bin/sh");
    shell_table[1] = null;
    index = 1;
    while (index < child_argument_count) {
        shell_table[index + 1] = arguments_table[index];
        index += 1;
    }
    shell_table[child_argument_count + 1] = null;
    var path_value: ?[]const u8 = null;
    for (entries, 0..) |entry, entry_index| {
        const text = __child_pack_text(memory, &offset, entry);
        environment_table[entry_index] = text;
        if (path_value == null and entry.len >= 5) {
            if (std.mem.eql(u8, entry[0..5], "PATH=")) {
                const value_pointer: [*]const u8 = @ptrCast(text);
                path_value = value_pointer[5..entry.len];
            }
        }
    }
    environment_table[entries.len] = null;
    var cwd_text: ?[*:0]const u8 = null;
    if (request.cwd) |cwd| {
        cwd_text = __child_pack_text(memory, &offset, cwd);
    }
    const candidate_capacity = __child_candidate_capacity(request.file, path_value);
    assert(offset + candidate_capacity <= memory.len);
    out.* = .{
        .file = file_text,
        .arguments = arguments_table,
        .shell_arguments = shell_table,
        .environment = environment_table,
        .cwd = cwd_text,
        .path_value = path_value,
        .candidate = memory.ptr + offset,
        .candidate_capacity = candidate_capacity,
    };
    assert(out.arguments[child_argument_count] == null);
    assert(out.environment[entries.len] == null);
}

//
// Copies `text` into `memory` at `offset` with a zero byte after it, moves `offset`
// past the copy and returns the copy as a C string, for __child_pack.
//
pub fn __child_pack_text(memory: []u8, offset: *u64, text: []const u8) [*:0]const u8 {
    assert(offset.* + text.len + 1 <= memory.len);
    assert(std.mem.indexOfScalar(u8, text, 0) == null);
    const start: u32 = @intCast(offset.*);
    @memcpy(memory[start..][0..text.len], text);
    memory[start + text.len] = 0;
    offset.* += text.len + 1;
    assert(memory[start + text.len] == 0);
    return @ptrCast(memory.ptr + start);
}

//
// Fills `out` from a wait status word of Linux and macOS: the low seven bits are the
// signal that ended the child, or zero when it exited, and the next byte is the exit
// code. The core dump bit past the signal is not reported, as node does not report it.
//
pub fn __child_exit_from_status(status: i32, out: *ChildExit) void {
    assert(status >= 0);
    const signal: u32 = @intCast(status & 0x7f);
    if (signal == 0) {
        out.* = .{
            .exited = true,
            .code = @intCast((status >> 8) & 0xff),
            .signal = 0,
        };
    } else {
        out.* = .{
            .exited = false,
            .code = 0,
            .signal = signal,
        };
    }
    assert(out.exited == (out.signal == 0));
}

//
// Starts the child `request` describes and fills `out` with its process id and the
// parent end of each pipe asked for, as ChildSpawned describes. Returns zero when the
// child started, or the system error number that stopped it, with out.pid zero and
// every descriptor -1. A failure to start the program at all, such as the file not
// being found, the working directory not being there or the user id being refused, is
// reported here and not as a child that exits with a code: on Linux and macOS the child
// writes the error number to a pipe the parent reads before returning, and on Windows
// CreateProcessW reports it itself. A script with no interpreter line, which the
// kernel refuses with ENOEXEC, is run through /bin/sh on Linux and macOS, as execvp
// and node run it. The parent ends of the pipes are blocking; child_set_nonblocking
// makes one nonblocking. On Windows a pipe at an index past two is a read end only,
// inherit past index two is refused because Windows has no descriptor there to
// inherit, and uid and gid are ignored.
//
pub fn child_spawn(
    platform: *const Platform,
    request: *const ChildRequest,
    out: *ChildSpawned,
) i32 {
    assert(request.file.len < (1 << 32));
    assert(request.stdio.len < (1 << 32));
    out.* = .{
        .pid = 0,
        .descriptors = [_]i64{-1} ** 64,
    };
    switch (platform.os) {
        .linux => {
            return platform_linux.child_spawn(platform.environment, request, out);
        },
        .macos => {
            return platform_macos.child_spawn(platform.imports, request, out);
        },
        .windows => {
            return platform_windows.child_spawn(
                platform.imports,
                platform.standard_input,
                platform.standard_output,
                platform.standard_error,
                request,
                out,
            );
        },
    }
}

//
// Waits for the child with process id `pid`, which child_spawn returned, and fills
// `out` with how it ended, as ChildExit describes. Returns zero when the child has
// ended and out is filled, one when `blocking` is not set and the child is still
// running, and otherwise the system error number that stopped the wait, such as the
// no-child error for a pid that is not a child of this process or was already waited
// for. A child that ended is reaped by the call that reports it, so waiting again for
// the same pid is the no-child error. On Windows the process handle child_spawn kept
// for the pid is waited on, or a handle opened by pid when none was kept.
//
pub fn child_wait(platform: *const Platform, pid: i64, blocking: bool, out: *ChildExit) i32 {
    assert(pid != std.math.minInt(i64));
    out.* = .{
        .exited = false,
        .code = 0,
        .signal = 0,
    };
    switch (platform.os) {
        .linux => {
            return platform_linux.child_wait(pid, blocking, out);
        },
        .macos => {
            return platform_macos.child_wait(platform.imports, pid, blocking, out);
        },
        .windows => {
            return platform_windows.child_wait(platform.imports, pid, blocking, out);
        },
    }
}

//
// Sets descriptor `descriptor`, a parent pipe end child_spawn returned, to
// nonblocking reads and writes when `nonblocking` is set and back to blocking when it
// is not, and returns zero or the system error number that stopped it. A nonblocking
// pipe read with no data ready fails through file_read with EAGAIN, 11 on Linux and 35
// on macOS, and on Windows with ERROR_NO_DATA, 232, where SetNamedPipeHandleState sets
// the pipe to nowait mode; a nonblocking write with no room fails the same way. The
// end of the pipe is still a file_read of no bytes on every system.
//
pub fn child_set_nonblocking(
    platform: *const Platform,
    descriptor: i64,
    nonblocking: bool,
) i32 {
    assert(descriptor != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.child_set_nonblocking(descriptor, nonblocking);
        },
        .macos => {
            return platform_macos.child_set_nonblocking(platform.imports, descriptor, nonblocking);
        },
        .windows => {
            return platform_windows.child_set_nonblocking(
                platform.imports,
                descriptor,
                nonblocking,
            );
        },
    }
}


//
// The socket functions below give node:net its access to TCP and Unix domain stream
// sockets. Every socket is nonblocking and is not inherited by a child process, so the
// caller waits with socket_poll and never blocks the event loop on one socket. A handle
// is the file descriptor on Linux and macOS and the socket handle as an integer on
// Windows; socket_close closes it, and on Linux and macOS file_close closes it too.
//
// Errors are the negative of an error number, so zero is success and a result below
// zero names the failure. On Linux and macOS the number is the errno of that system,
// which differs between them: EAGAIN is 11 on Linux and 35 on macOS, EINPROGRESS 115
// and 36, EINTR 4 on both, EPIPE 32 on both, ECONNRESET 104 and 54, ECONNREFUSED 111
// and 61, EADDRINUSE 98 and 48, EADDRNOTAVAIL 99 and 49, ENOTCONN 107 and 57,
// EAFNOSUPPORT 97 and 47, EOPNOTSUPP 95 and 102, ENAMETOOLONG 36 and 63. The file
// functions return the positive Windows error code on Windows, which node:fs translates;
// the socket functions instead map each Windows socket error to the negative of the
// Linux errno of the same meaning, so EAGAIN is -11 and EINPROGRESS -115 there as on
// Linux. A caller that compares an error against a number therefore needs the numbers
// of the system it runs on for Linux and macOS, and the Linux numbers on Windows.
//
// socket_resolve is the exception: its errors are the negative EAI codes getaddrinfo
// returns on Linux, on every operating system, documented at socket_resolve.
//
// One read or write moves at most 0x7ffff000 bytes, the most one Linux call moves, so a
// longer buffer is moved over more than one call by the caller. Writing to a socket the
// other end closed reports EPIPE and never raises SIGPIPE: Linux sends with
// MSG_NOSIGNAL and macOS sets SO_NOSIGPIPE on every socket it opens or accepts.
//

//
// Opens a nonblocking stream socket of `family`, 4 for IPv4, 6 for IPv6 and 0 for a
// Unix domain socket, and returns its handle, or the negative error that stopped it: the
// address family error for another family. On Windows the first socket call starts the
// socket library, which the process then keeps for its whole life.
//
pub fn socket_open(platform: *const Platform, family: u32) i64 {
    assert(family < (1 << 31));
    if (platform.test_without_ipv6 and family == 6) {
        // EAFNOSUPPORT, in macOS's numbers there and in Linux's on Linux and Windows.
        return if (platform.os == .macos) -47 else -97;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_open(family);
        },
        .macos => {
            return platform_macos.socket_open(platform.imports, family);
        },
        .windows => {
            return platform_windows.socket_open(platform.imports, family);
        },
    }
}

//
// Binds `handle` to `endpoint`. With `reuse_address` set, SO_REUSEADDR is set before the
// bind, so a local address in the time-wait state can be bound again; on Windows that
// option also lets another socket bind an address already bound, which is the meaning
// Windows gives it. With `ipv6_only` set on an IPv6 socket, IPV6_V6ONLY is set before
// the bind, so the socket takes IPv6 connections only and no IPv4-mapped ones; on a
// socket of another family the option is ignored. An endpoint that is not valid, as
// __socket_endpoint_valid defines it, fails with the invalid argument error and no call
// is made. A Unix domain path past the length the system holds, 107 bytes on Linux and
// Windows and 103 on macOS for a path in the file system, fails with the name-too-long
// error. Binding does not remove a socket file already at a Unix domain path.
//
pub fn socket_bind(
    platform: *const Platform,
    handle: i64,
    endpoint: *const SocketEndpoint,
    reuse_address: bool,
    ipv6_only: bool,
) i32 {
    assert(handle != std.math.minInt(i64));
    assert(endpoint.family < (1 << 31));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_bind(handle, endpoint, reuse_address, ipv6_only);
        },
        .macos => {
            return platform_macos.socket_bind(
                platform.imports,
                handle,
                endpoint,
                reuse_address,
                ipv6_only,
            );
        },
        .windows => {
            return platform_windows.socket_bind(
                platform.imports,
                handle,
                endpoint,
                reuse_address,
                ipv6_only,
            );
        },
    }
}

//
// Listens on the bound socket `handle` with a queue of `backlog` connections waiting to
// be accepted. The system cuts a backlog past its own limit down to that limit.
//
pub fn socket_listen(platform: *const Platform, handle: i64, backlog: u32) i32 {
    assert(handle != std.math.minInt(i64));
    assert(backlog < (1 << 31));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_listen(handle, backlog);
        },
        .macos => {
            return platform_macos.socket_listen(platform.imports, handle, backlog);
        },
        .windows => {
            return platform_windows.socket_listen(platform.imports, handle, backlog);
        },
    }
}

//
// Accepts one connection waiting on the listening socket `handle` and returns the new
// socket's handle, nonblocking and not inherited like socket_open makes, with the other
// end's endpoint in `out`. When no connection is waiting the result is the negative
// EAGAIN error, and `out` is zeroed. A Unix domain peer with no name gives an endpoint
// of family 0 and no path.
//
pub fn socket_accept(platform: *const Platform, handle: i64, out: *SocketEndpoint) i64 {
    assert(handle != std.math.minInt(i64));
    out.* = std.mem.zeroes(SocketEndpoint);
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_accept(handle, out);
        },
        .macos => {
            return platform_macos.socket_accept(platform.imports, handle, out);
        },
        .windows => {
            return platform_windows.socket_accept(platform.imports, handle, out);
        },
    }
}

//
// Starts connecting `handle` to `endpoint`. Zero means the connection is made, which a
// Unix domain socket and a loopback connection can do at once. The negative EINPROGRESS
// error means the connection is being made: the caller waits for the socket to become
// writable with socket_poll, then reads socket_connect_error. Any other negative error
// is the failure itself, such as ECONNREFUSED for a port with no listener, which a
// loopback connection can also report at once. An invalid endpoint fails as socket_bind
// describes. Calling connect again while a connection is being made reports EALREADY,
// and on a connected socket EISCONN, as the system reports them.
//
pub fn socket_connect(
    platform: *const Platform,
    handle: i64,
    endpoint: *const SocketEndpoint,
) i32 {
    assert(handle != std.math.minInt(i64));
    assert(endpoint.family < (1 << 31));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_connect(handle, endpoint);
        },
        .macos => {
            return platform_macos.socket_connect(platform.imports, handle, endpoint);
        },
        .windows => {
            return platform_windows.socket_connect(platform.imports, handle, endpoint);
        },
    }
}

//
// Returns the error a connection being made on `handle` finished with, from SO_ERROR:
// zero when it connected, or the negative error that stopped it, such as ECONNREFUSED.
// Reading it clears it, as SO_ERROR does, so a second call reports zero. It is read
// after socket_poll reports the socket writable or in error for a connection
// socket_connect left in progress.
//
pub fn socket_connect_error(platform: *const Platform, handle: i64) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_connect_error(handle);
        },
        .macos => {
            return platform_macos.socket_connect_error(platform.imports, handle);
        },
        .windows => {
            return platform_windows.socket_connect_error(platform.imports, handle);
        },
    }
}

//
// Reads up to buffer.len bytes from `handle` into `buffer` and returns how many were
// read, zero when the other end closed its writing side and every byte it sent has been
// read, or the negative error that stopped the read: EAGAIN when no data is waiting, so
// the caller waits with socket_poll and reads again. The buffer must hold at least one
// byte, so a zero return is never an empty buffer.
//
pub fn socket_read(platform: *const Platform, handle: i64, buffer: []u8) i64 {
    assert(handle != std.math.minInt(i64));
    assert(buffer.len > 0);
    assert(buffer.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_read(handle, buffer);
        },
        .macos => {
            return platform_macos.socket_read(platform.imports, handle, buffer);
        },
        .windows => {
            return platform_windows.socket_read(platform.imports, handle, buffer);
        },
    }
}

//
// Writes up to bytes.len bytes of `bytes` to `handle` and returns how many were taken,
// which can be fewer than bytes.len, or the negative error that stopped the write:
// EAGAIN when the socket can take no more for now, so the caller waits for it to become
// writable and writes the rest, and EPIPE when the other end has closed. The bytes must
// hold at least one byte.
//
pub fn socket_write(platform: *const Platform, handle: i64, bytes: []const u8) i64 {
    assert(handle != std.math.minInt(i64));
    assert(bytes.len > 0);
    assert(bytes.len < (1 << 32));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_write(handle, bytes);
        },
        .macos => {
            return platform_macos.socket_write(platform.imports, handle, bytes);
        },
        .windows => {
            return platform_windows.socket_write(platform.imports, handle, bytes);
        },
    }
}

//
// Shuts down the reading side of `handle` when `read_side` is set and the writing side
// when `write_side` is set, so the other end reads the end of the stream after the bytes
// already sent when the writing side shuts down. Shutting down neither side is the
// invalid argument error. A socket that is not connected reports ENOTCONN, as the system
// reports it.
//
pub fn socket_shutdown(
    platform: *const Platform,
    handle: i64,
    read_side: bool,
    write_side: bool,
) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_shutdown(handle, read_side, write_side);
        },
        .macos => {
            return platform_macos.socket_shutdown(platform.imports, handle, read_side, write_side);
        },
        .windows => {
            return platform_windows.socket_shutdown(
                platform.imports,
                handle,
                read_side,
                write_side,
            );
        },
    }
}

//
// Closes `handle`. The close is made once: a close a signal interrupts may or may not
// have closed the socket, and making it again could close a socket another part of the
// program opened in between, so the error is reported and the handle is not used again
// either way. Closing does not remove a Unix domain socket file the socket was bound to.
//
pub fn socket_close(platform: *const Platform, handle: i64) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_close(handle);
        },
        .macos => {
            return platform_macos.socket_close(platform.imports, handle);
        },
        .windows => {
            return platform_windows.socket_close(platform.imports, handle);
        },
    }
}

//
// Fills `out` with the local endpoint of `handle`, the address and port it is bound to,
// which is how a caller learns the port the system chose for a bind to port 0. An
// unbound socket reports its family with a zero address and port, and a Unix domain
// socket with no name an endpoint of family 0 and no path.
//
pub fn socket_local_endpoint(platform: *const Platform, handle: i64, out: *SocketEndpoint) i32 {
    assert(handle != std.math.minInt(i64));
    out.* = std.mem.zeroes(SocketEndpoint);
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_local_endpoint(handle, out);
        },
        .macos => {
            return platform_macos.socket_local_endpoint(platform.imports, handle, out);
        },
        .windows => {
            return platform_windows.socket_local_endpoint(platform.imports, handle, out);
        },
    }
}

//
// Fills `out` with the remote endpoint of `handle`, the address and port of the other
// end of a connected socket. A socket that is not connected reports ENOTCONN.
//
pub fn socket_remote_endpoint(platform: *const Platform, handle: i64, out: *SocketEndpoint) i32 {
    assert(handle != std.math.minInt(i64));
    out.* = std.mem.zeroes(SocketEndpoint);
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_remote_endpoint(handle, out);
        },
        .macos => {
            return platform_macos.socket_remote_endpoint(platform.imports, handle, out);
        },
        .windows => {
            return platform_windows.socket_remote_endpoint(platform.imports, handle, out);
        },
    }
}

//
// Sets TCP_NODELAY on `handle` to `enabled`, so small writes go out at once instead of
// waiting for more data to join them when it is set. A Unix domain socket has no such
// option and reports the error the system gives for it.
//
pub fn socket_set_no_delay(platform: *const Platform, handle: i64, enabled: bool) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_set_no_delay(handle, enabled);
        },
        .macos => {
            return platform_macos.socket_set_no_delay(platform.imports, handle, enabled);
        },
        .windows => {
            return platform_windows.socket_set_no_delay(platform.imports, handle, enabled);
        },
    }
}

//
// Sets SO_KEEPALIVE on `handle` to `enabled`, so the system probes a connection that has
// been idle and reports a dead one. When `delay_seconds` is above zero it is also the
// idle time before the first probe, in seconds; zero leaves the system's own idle time,
// two hours on each of the three systems, as it is. The time between probes and the
// probe count stay the system's own.
//
pub fn socket_set_keep_alive(
    platform: *const Platform,
    handle: i64,
    enabled: bool,
    delay_seconds: u32,
) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_set_keep_alive(handle, enabled, delay_seconds);
        },
        .macos => {
            return platform_macos.socket_set_keep_alive(
                platform.imports,
                handle,
                enabled,
                delay_seconds,
            );
        },
        .windows => {
            return platform_windows.socket_set_keep_alive(
                platform.imports,
                handle,
                enabled,
                delay_seconds,
            );
        },
    }
}

//
// Sets the type of service byte of `handle` to `value`, from 0 to 255: IP_TOS on an
// IPv4 socket and the traffic class, IPV6_TCLASS, on an IPv6 socket. A value past 255
// is the invalid argument error, and a Unix domain socket reports the not supported
// error.
//
pub fn socket_set_type_of_service(platform: *const Platform, handle: i64, value: u32) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_set_type_of_service(handle, value);
        },
        .macos => {
            return platform_macos.socket_set_type_of_service(platform.imports, handle, value);
        },
        .windows => {
            return platform_windows.socket_set_type_of_service(platform.imports, handle, value);
        },
    }
}

//
// Returns the type of service byte of `handle`, from 0 to 255, read as
// socket_set_type_of_service sets it, or the negative error that stopped the read. An
// IPv6 socket whose traffic class was never set reports zero, where the system reports
// its own unset value.
//
pub fn socket_type_of_service(platform: *const Platform, handle: i64) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_type_of_service(handle);
        },
        .macos => {
            return platform_macos.socket_type_of_service(platform.imports, handle);
        },
        .windows => {
            return platform_windows.socket_type_of_service(platform.imports, handle);
        },
    }
}

//
// Waits until one of the sockets in `polls` is ready in a way its wanted bits name, or
// `timeout_milliseconds` passes, and fills each entry's ready bits, as SocketPoll
// describes. A timeout of -1 waits without a limit and a timeout of 0 returns at once
// with the readiness of the moment; a timeout below -1 and a wanted bit outside the
// socket_poll bits are the invalid argument error. Zero is returned when the wait
// finished, whether or not a socket is ready, so a timeout with no socket ready is zero
// with every ready field zero. A signal that interrupts the wait is the negative EINTR
// error, so the event loop can deliver the signal and wait again. A handle that is not
// an open socket gets the error bit on Linux and macOS, where poll reports POLLNVAL for
// it; on Windows a handle of zero or below gets the error bit the same way, and a
// positive handle that is not a socket fails the whole wait with the not-a-socket error,
// which is what WSAPoll reports. Waiting on no sockets sleeps for the timeout.
//
pub fn socket_poll(platform: *const Platform, polls: []SocketPoll, timeout_milliseconds: i32) i32 {
    assert(polls.len < (1 << 32));
    for (polls) |*entry| {
        entry.ready = 0;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_poll(polls, timeout_milliseconds);
        },
        .macos => {
            return platform_macos.socket_poll(platform.imports, polls, timeout_milliseconds);
        },
        .windows => {
            return platform_windows.socket_poll(platform.imports, polls, timeout_milliseconds);
        },
    }
}

//
// Looks up `host` and fills `out` with the endpoints it names, each with
// `service_port` as its port, writing how many were filled to `out_count`. The call
// blocks until the lookup answers, as getaddrinfo does, so a caller that must not block
// the event loop calls it off that loop. `family_hint` is 0 for either family, 4 for
// IPv4 only and 6 for IPv6 only. A numeric host, in the inet_aton and inet_pton forms
// __socket_parse_numeric reads, with an IPv6 zone naming an interface or its number, is
// answered without a lookup; a numeric host of the other family than the hint is the
// name-not-found error. More endpoints than `out` holds are cut short at the length of
// `out`, and `out_count` is that length, so a caller that needs every endpoint gives
// room for as many as it can use. The order is the order the system returns on macOS and
// Windows; on Linux, which has no C library and so no getaddrinfo, the lookup reads
// /etc/hosts first, then asks the name servers of /etc/resolv.conf, with its search
// domains, over UDP and over TCP when an answer is cut short, and returns IPv4 endpoints
// before IPv6 ones. The name "localhost" is answered with the loopback addresses when
// /etc/hosts does not name it, and is never sent to a name server.
//
// The errors are the negative EAI codes of getaddrinfo on Linux, the same on every
// operating system, so a caller reads one set of numbers: -2 the name is not known,
// -3 a temporary failure in name resolution, -4 a failure that retrying will not fix,
// -5 the name is known but has no address of the family asked for, -6 the family hint
// is not one this interface takes, -7 the socket type is not supported, -8 the port is
// past 65535, -10 the system ran out of
// memory for the lookup, -11 a system error stopped the lookup, and -22 no room was
// given to write an endpoint into or the host text holds a zero byte. On Linux a name
// server that does not answer within the time /etc/resolv.conf allows is -3, and a name
// the servers answer that they do not know is -2.
//
// Writes the host name the system gives for `endpoint`'s address into `buffer` and returns
// it, as getnameinfo gives it for dns.lookupService, or returns null where the system gives
// none or this layer does not ask it. Only Windows asks the system, through GetNameInfoW;
// the other systems answer from the hosts file and the name servers, as node:dns does.
//
pub fn socket_name_info(platform: *const Platform, endpoint: *const SocketEndpoint, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .windows => {
            return platform_windows.socket_name_info(platform.imports, endpoint, buffer);
        },
        .linux, .macos => {
            return null;
        },
    }
}

//
pub fn socket_resolve(
    platform: *const Platform,
    host: []const u8,
    service_port: u32,
    family_hint: u32,
    out: []SocketEndpoint,
    out_count: *u32,
) i32 {
    assert(host.len < (1 << 32));
    assert(out.len < (1 << 32));
    out_count.* = 0;
    switch (platform.os) {
        .linux => {
            return platform_linux.socket_resolve(host, service_port, family_hint, out, out_count);
        },
        .macos => {
            return platform_macos.socket_resolve(
                platform.imports,
                host,
                service_port,
                family_hint,
                out,
                out_count,
            );
        },
        .windows => {
            return platform_windows.socket_resolve(
                platform.imports,
                host,
                service_port,
                family_hint,
                out,
                out_count,
            );
        },
    }
}



//
// The datagram socket functions below give node:dgram its UDP sockets, as libuv's
// uv_udp_* functions give node's udp_wrap.cc. A datagram socket is opened with
// datagram_open and bound with datagram_bind; connect, close, the local and remote
// endpoints and polling use the stream socket functions above, socket_connect,
// socket_close, socket_local_endpoint, socket_remote_endpoint and socket_poll, which
// work on a datagram socket as they do on a stream one. Errors are negative errno values
// in the form the stream socket functions give them: the system's own numbers on Linux
// and macOS, and the Linux numbers on Windows.
//

//
// The flags datagram_bind takes, with the values libuv gives UV_UDP_IPV6ONLY,
// UV_UDP_REUSEADDR and UV_UDP_REUSEPORT, so node:dgram passes the flags its bind
// builds unchanged. Every other bit is the invalid argument error, as uv_udp_bind
// refuses it.
//
pub const datagram_bind_ipv6_only: u32 = 1;
pub const datagram_bind_reuse_address: u32 = 4;
pub const datagram_bind_reuse_port: u32 = 64;
pub const datagram_bind_flags_all: u32 = 69;

//
// The integer options datagram_set_option sets, each at the IPv4 or the IPv6 level as
// its `ipv6` argument picks, as libuv picks by the family a socket was bound in:
// SO_BROADCAST, whose level is the socket's own whatever the family; IP_TTL or
// IPV6_UNICAST_HOPS (IPV6_HOPLIMIT on Windows); IP_MULTICAST_TTL or IPV6_MULTICAST_HOPS;
// and IP_MULTICAST_LOOP or IPV6_MULTICAST_LOOP.
//
pub const DatagramOption = enum(u32) {
    //
    // Whether the socket may send to a broadcast address.
    //
    broadcast,

    //
    // The hop limit of the unicast datagrams the socket sends.
    //
    ttl,

    //
    // The hop limit of the multicast datagrams the socket sends.
    //
    multicast_ttl,

    //
    // Whether the socket receives the multicast datagrams it sends itself.
    //
    multicast_loop,
};

//
// Opens a nonblocking datagram socket of `family`, 4 for IPv4 or 6 for IPv6, close on
// exec and not inherited, and returns its handle, or the negative error that stopped
// it: the address family error for another family. On Windows the first socket call
// starts the socket library, as socket_open does.
//
pub fn datagram_open(platform: *const Platform, family: u32) i64 {
    assert(family < (1 << 31));
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_open(family);
        },
        .macos => {
            return platform_macos.datagram_open(platform.imports, family);
        },
        .windows => {
            return platform_windows.datagram_open(platform.imports, family);
        },
    }
}

//
// Binds the datagram socket `handle` to `endpoint`, an IPv4 or IPv6 endpoint, with the
// datagram_bind flags in `flags`, as uv_udp_bind does: a flag outside them, and
// datagram_bind_ipv6_only for an endpoint that is not IPv6, are the invalid argument
// error before any call. datagram_bind_reuse_address sets SO_REUSEADDR on Linux and
// Windows and SO_REUSEPORT on macOS, which is the option there that lets two sockets
// bind one address; datagram_bind_reuse_port sets SO_REUSEPORT on Linux and is the not
// supported error on macOS and Windows, as libuv makes it. On Windows an IPv6 socket
// bound without datagram_bind_ipv6_only has IPV6_V6ONLY turned off, since Windows turns
// it on by default and libuv turns it off. A bind that fails with the address family
// error reports the invalid argument error instead, as libuv reports it.
//
pub fn datagram_bind(
    platform: *const Platform,
    handle: i64,
    endpoint: *const SocketEndpoint,
    flags: u32,
) i32 {
    assert(handle != std.math.minInt(i64));
    assert(endpoint.family < (1 << 31));
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_bind(handle, endpoint, flags);
        },
        .macos => {
            return platform_macos.datagram_bind(platform.imports, handle, endpoint, flags);
        },
        .windows => {
            return platform_windows.datagram_bind(platform.imports, handle, endpoint, flags);
        },
    }
}

//
// Sends `bytes` as one datagram on `handle` to `endpoint`, or to the address the socket
// is connected to when `endpoint` is null, and returns how many bytes were sent, or the
// negative error that stopped the send: EAGAIN when the socket can take no datagram for
// now, so the caller waits for it to become writable and sends again. A datagram of no
// bytes is sent as one, as UDP allows. The bytes must be fewer than 2^31.
//
pub fn datagram_send(
    platform: *const Platform,
    handle: i64,
    bytes: []const u8,
    endpoint: ?*const SocketEndpoint,
) i64 {
    assert(handle != std.math.minInt(i64));
    assert(bytes.len < (1 << 31));
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_send(handle, bytes, endpoint);
        },
        .macos => {
            return platform_macos.datagram_send(platform.imports, handle, bytes, endpoint);
        },
        .windows => {
            return platform_windows.datagram_send(platform.imports, handle, bytes, endpoint);
        },
    }
}

//
// Receives one datagram on `handle` into `buffer` and returns how many of its bytes were
// written, with the sender in `out`, or the negative error that stopped it: EAGAIN when
// no datagram is waiting. A datagram longer than the buffer gives the buffer's length
// and loses the rest, as UDP does. A datagram of no bytes gives zero with its sender in
// `out`. On Windows a reset report, which Windows leaves after a datagram sent to a port
// with no socket, is skipped and the next datagram read, as libuv skips it. The buffer
// must hold at least one byte.
//
pub fn datagram_receive(
    platform: *const Platform,
    handle: i64,
    buffer: []u8,
    out: *SocketEndpoint,
) i64 {
    assert(handle != std.math.minInt(i64));
    assert(buffer.len > 0);
    assert(buffer.len < (1 << 31));
    out.* = std.mem.zeroes(SocketEndpoint);
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_receive(handle, buffer, out);
        },
        .macos => {
            return platform_macos.datagram_receive(platform.imports, handle, buffer, out);
        },
        .windows => {
            return platform_windows.datagram_receive(platform.imports, handle, buffer, out);
        },
    }
}

//
// Takes the default destination off the connected datagram socket `handle` with a
// connect to an AF_UNSPEC address, as uv_udp_connect does with no address. macOS
// reports the address family or invalid argument error for that connect after it has
// disconnected the socket, and those two are success there, as libuv takes them on the
// BSDs.
//
pub fn datagram_disconnect(platform: *const Platform, handle: i64) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_disconnect(handle);
        },
        .macos => {
            return platform_macos.datagram_disconnect(platform.imports, handle);
        },
        .windows => {
            return platform_windows.datagram_disconnect(platform.imports, handle);
        },
    }
}

//
// Sets the integer option `option` of the datagram socket `handle` to `value`, at the
// IPv6 level when `ipv6` is set and the IPv4 level otherwise, as DatagramOption
// describes. The value is passed as the system takes it; the caller checks its range
// first, as libuv does.
//
pub fn datagram_set_option(
    platform: *const Platform,
    handle: i64,
    ipv6: bool,
    option: DatagramOption,
    value: i32,
) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_set_option(handle, ipv6, option, value);
        },
        .macos => {
            return platform_macos.datagram_set_option(platform.imports, handle, ipv6, option, value);
        },
        .windows => {
            return platform_windows.datagram_set_option(
                platform.imports,
                handle,
                ipv6,
                option,
                value,
            );
        },
    }
}

//
// Reads or sets the receive buffer size of `handle` when `receive` is set, SO_RCVBUF,
// or its send buffer size otherwise, SO_SNDBUF, as uv_recv_buffer_size and
// uv_send_buffer_size do: a `value` of zero is filled with the size the system reports,
// which Linux reports as twice the size set, and any other value is set. Returns zero or
// the negative error that stopped it.
//
pub fn datagram_buffer_size(
    platform: *const Platform,
    handle: i64,
    receive: bool,
    value: *i32,
) i32 {
    assert(handle != std.math.minInt(i64));
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_buffer_size(handle, receive, value);
        },
        .macos => {
            return platform_macos.datagram_buffer_size(platform.imports, handle, receive, value);
        },
        .windows => {
            return platform_windows.datagram_buffer_size(platform.imports, handle, receive, value);
        },
    }
}

//
// Joins the multicast group `group` on `handle` when `join` is set and leaves it
// otherwise, on the interface `interface` names or the system's choice when it is null:
// IP_ADD_MEMBERSHIP or IP_DROP_MEMBERSHIP with the interface's IPv4 address for an IPv4
// group, and IPV6_JOIN_GROUP or IPV6_LEAVE_GROUP with the interface's scope id for an
// IPv6 group, as libuv's uv__udp_set_membership4 and uv__udp_set_membership6 do.
//
pub fn datagram_membership(
    platform: *const Platform,
    handle: i64,
    group: *const SocketEndpoint,
    interface: ?*const SocketEndpoint,
    join: bool,
) i32 {
    assert(handle != std.math.minInt(i64));
    assert(group.family == 4 or group.family == 6);
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_membership(handle, group, interface, join);
        },
        .macos => {
            return platform_macos.datagram_membership(platform.imports, handle, group, interface, join);
        },
        .windows => {
            return platform_windows.datagram_membership(
                platform.imports,
                handle,
                group,
                interface,
                join,
            );
        },
    }
}

//
// Joins or leaves the source-specific multicast group `group` from `source` on
// `handle`, as datagram_membership does for a group: IP_ADD_SOURCE_MEMBERSHIP or
// IP_DROP_SOURCE_MEMBERSHIP for IPv4, with the interface's IPv4 address, and
// MCAST_JOIN_SOURCE_GROUP or MCAST_LEAVE_SOURCE_GROUP for IPv6, with the interface's
// scope id, as libuv's uv__udp_set_source_membership4 and 6 do. The group and the source
// are of one family.
//
pub fn datagram_source_membership(
    platform: *const Platform,
    handle: i64,
    group: *const SocketEndpoint,
    source: *const SocketEndpoint,
    interface: ?*const SocketEndpoint,
    join: bool,
) i32 {
    assert(handle != std.math.minInt(i64));
    assert(group.family == source.family);
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_source_membership(handle, group, source, interface, join);
        },
        .macos => {
            return platform_macos.datagram_source_membership(
                platform.imports,
                handle,
                group,
                source,
                interface,
                join,
            );
        },
        .windows => {
            return platform_windows.datagram_source_membership(
                platform.imports,
                handle,
                group,
                source,
                interface,
                join,
            );
        },
    }
}

//
// Sets the interface the multicast datagrams of `handle` leave from: IP_MULTICAST_IF
// with the IPv4 address of `interface` for an IPv4 endpoint and IPV6_MULTICAST_IF with
// its scope id for an IPv6 one, as uv_udp_set_multicast_interface does.
//
pub fn datagram_set_multicast_interface(
    platform: *const Platform,
    handle: i64,
    interface: *const SocketEndpoint,
) i32 {
    assert(handle != std.math.minInt(i64));
    assert(interface.family == 4 or interface.family == 6);
    switch (platform.os) {
        .linux => {
            return platform_linux.datagram_set_multicast_interface(handle, interface);
        },
        .macos => {
            return platform_macos.datagram_set_multicast_interface(platform.imports, handle, interface);
        },
        .windows => {
            return platform_windows.datagram_set_multicast_interface(
                platform.imports,
                handle,
                interface,
            );
        },
    }
}


//
// Returns the interface index a zone written after the % of an IPv6 address names, as
// libuv's uv_ip6_addr reads it for a datagram socket's address: if_nametoindex of the
// name on Linux and macOS, which gives zero for a name no interface has, and on Windows
// the decimal number the zone starts with, as atoi reads it, zero when it starts with no
// digit.
//
pub fn interface_index(platform: *const Platform, name: []const u8) u32 {
    assert(name.len < (1 << 31));
    if (name.len == 0) {
        return 0;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.__socket_interface_index(name);
        },
        .macos => {
            return platform_macos.interface_index(platform.imports, name);
        },
        .windows => {
            var index: u64 = 0;
            for (name) |byte| {
                if (byte < '0' or byte > '9') {
                    break;
                }
                index = index * 10 + (byte - '0');
                if (index > std.math.maxInt(u32)) {
                    return std.math.maxInt(u32);
                }
            }
            return @intCast(index);
        },
    }
}


test {
    _ = @import("platform.test.zig");
}
