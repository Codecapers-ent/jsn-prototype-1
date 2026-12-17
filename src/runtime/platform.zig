//
// Gives the runtime its only access to the operating system: the standard streams, mapping
// and protecting pages, the clocks, sleeping, random bytes, the local time zone, the
// program's arguments and environment, the process operations process.* needs, signals,
// the file operations node:fs needs and ending the process. Linux is reached by raw
// system calls in platform-linux.zig.
// macOS and Windows are reached through a table of library function addresses that the
// executable's startup code passes to jsn_runtime_start, because neither has a stable system call
// interface: the executable writers import exactly the functions named in macos_imports and
// windows_imports, in that order, and put their addresses in the table.
//
// The table on macOS lists libSystem functions, called with the C calling convention. The table on
// Windows lists kernel32.dll functions and ProcessPrng from bcryptprimitives.dll, called with the
// Microsoft x64 calling convention. Each entry is the 64-bit address the loader bound.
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
// The family of a network address, with the values the socket interfaces use for AF_INET and
// AF_INET6 on Linux and Windows. macOS numbers AF_INET6 30 in its socket interface; the
// platform code translates, so this type always holds 4 or 6.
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
// The result of reading a process priority: the priority, from -20 to 19, or the system error
// number that stopped the read, an errno on Linux and macOS and a Windows error code on
// Windows, so os.getPriority can throw the error node throws.
//
pub const PriorityResult = union(enum) {
    value: i32,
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
    pub const localtime_r: u32 = 8;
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
    pub const host_statistics64: u32 = 26;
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
        .name = "localtime_r",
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
        .name = "host_statistics64",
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
    pub const GetTimeZoneInformation: u32 = 10;
    pub const SystemTimeToTzSpecificLocalTime: u32 = 11;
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
        .name = "GetTimeZoneInformation",
    },
    .{
        .library = "kernel32.dll",
        .name = "SystemTimeToTzSpecificLocalTime",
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
};

comptime {
    assert(macos_imports.len == macos_index.statfs_aarch64 + 1);
    assert(windows_imports.len == windows_index.SetFileInformationByHandle + 1);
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
// Returns the offset of local time from UTC, in minutes east of Greenwich, at a moment given in
// milliseconds since the epoch, for Date's local time functions. Linux executables run in UTC.
//
pub fn local_offset_minutes(platform: *const Platform, epoch_milliseconds: i64) i32 {
    switch (platform.os) {
        .linux => {
            return 0;
        },
        .macos => {
            return platform_macos.local_offset_minutes(platform.imports, epoch_milliseconds);
        },
        .windows => {
            return platform_windows.local_offset_minutes(platform.imports, epoch_milliseconds);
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
// Reads up to buffer.len bytes from standard input, waiting until some arrive or the
// input ends, for process.stdin. Returns how many bytes were read, zero at the end of
// the input, or the negative of the error number that stopped the read: an errno on
// Linux and macOS and a Windows error code on Windows. A signal can stop the read with
// EINTR on Linux and macOS when its handler was installed without restart; the handlers
// install_signal_handler installs restart the read, so a caller that wants the signal
// delivered while it waits must not block here.
//
pub fn read_standard_input(platform: *const Platform, buffer: []u8) i64 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.read_standard_input(buffer);
        },
        .macos => {
            return platform_macos.read_standard_input(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.read_standard_input(
                platform.imports,
                platform.standard_input,
                buffer,
            );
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

test {
    _ = @import("platform.test.zig");
}
