//
// The C library functions the C libraries linked into a runtime image name: brotli and zstd,
// which node:zlib's handles use (docs/zlib.md). A runtime image has no C library, so each
// function here is a call into the runtime: malloc, calloc and free take blocks from the
// runtime's system memory, exit ends the process through the platform layer, log2 is a port of
// glibc's and __fpclassifyl a port of musl's. node's handles give brotli and zstd their own allocators, as node_zlib.cc's
// CompressionStreamMemoryOwner does, so malloc, calloc and free are what the libraries fall
// back to when they are given none. The functions are exported with hidden visibility, so they
// stay out of the image's dynamic symbol table, and only into a runtime image: a unit test
// binary links the host's C library instead, as build.zig's link_c_library says.
//

const std = @import("std");
const builtin = @import("builtin");
const platform_module = @import("platform.zig");
const system_memory_module = @import("system-memory.zig");

const SystemMemory = system_memory_module.SystemMemory;

//
// The runtime's system memory, which malloc takes its blocks from. jsn_runtime_start sets it
// once the runtime is made; a C function has no argument that could carry it.
//
pub var system_memory: ?*SystemMemory = null;

//
// The bytes kept before each block malloc gives, which hold the block's whole length: 16, so
// the block keeps the 16-byte alignment of max_align_t that C's malloc promises, as node's
// reserveSizeAndAlign keeps it.
//
pub const header_length: usize = 16;

//
// Sets the system memory malloc takes its blocks from.
//
pub fn set_system_memory(memory: *SystemMemory) void {
    system_memory = memory;
}

//
// C's malloc: `size` bytes aligned to 16, or null when the memory runs out or no runtime has
// been made yet.
//
pub fn malloc(size: usize) callconv(.c) ?*anyopaque {
    const memory = system_memory orelse return null;
    const total = std.math.add(usize, size, header_length) catch return null;
    const block = system_memory_module.allocator_of(memory).alignedAlloc(u8, .@"16", total) catch return null;
    std.mem.writeInt(usize, block[0..@sizeOf(usize)], total, .little);
    return block.ptr + header_length;
}

//
// C's calloc: `count` * `size` bytes set to zero, or null when the product overflows or the
// memory runs out.
//
pub fn calloc(count: usize, size: usize) callconv(.c) ?*anyopaque {
    const length = std.math.mul(usize, count, size) catch return null;
    const pointer = malloc(length) orelse return null;
    @memset(@as([*]u8, @ptrCast(pointer))[0..length], 0);
    return pointer;
}

//
// C's free: gives back a block malloc or calloc gave, reading its length from before it. A null
// pointer does nothing.
//
pub fn free(pointer: ?*anyopaque) callconv(.c) void {
    const given = pointer orelse return;
    const block: [*]align(16) u8 = @alignCast(@as([*]u8, @ptrCast(given)) - header_length);
    const total = std.mem.readInt(usize, block[0..@sizeOf(usize)], .little);
    system_memory_module.allocator_of(system_memory.?).free(block[0..total]);
}

//
// C's exit: ends the process with `status`. brotli's encoder calls it when an allocation fails.
//
pub fn exit(status: c_int) callconv(.c) noreturn {
    const memory = system_memory.?;
    platform_module.exit_process(memory.platform, @truncate(@as(c_uint, @bitCast(status))));
}

//
// C's log2, which brotli's encoder uses to estimate costs: a port of glibc's __log2
// (sysdeps/ieee754/dbl-64/e_log2.c with its data in e_log2_data.c), the log2 node's Linux
// builds call, in its form without __FP_FAST_FMA. It is written out rather than taken from
// std.math.log2, which lowers to a call of log2 itself on a freestanding target and would
// call this function forever.
//
pub fn log2(x: f64) callconv(.c) f64 {
    const ix: u64 = @bitCast(x);
    const top: u32 = @intCast(ix >> 48);
    const lo_bound: u64 = @bitCast(@as(f64, 1.0 - 0x1.5b51p-5));
    const hi_bound: u64 = @bitCast(@as(f64, 1.0 + 0x1.6ab2p-5));
    if (ix -% lo_bound < hi_bound - lo_bound) {
        // Handle close to 1.0 inputs separately.
        if (ix == @as(u64, @bitCast(@as(f64, 1.0)))) {
            return 0;
        }
        const r = x - 1.0;
        const rhi: f64 = @bitCast(@as(u64, @bitCast(r)) & (~@as(u64, 0) << 32));
        const rlo = r - rhi;
        const hi = rhi * log2_invln2hi;
        var lo = rlo * log2_invln2hi + r * log2_invln2lo;
        const r2 = r * r;
        const r4 = r2 * r2;
        const B = log2_poly1;
        const p = r2 * (B[0] + r * B[1]);
        var y = hi + p;
        lo += hi - y + p;
        lo += r4 * (B[2] + r * B[3] + r2 * (B[4] + r * B[5]) +
            r4 * (B[6] + r * B[7] + r2 * (B[8] + r * B[9])));
        y += lo;
        return y;
    }
    var bits = ix;
    if (top -% 0x0010 >= 0x7ff0 - 0x0010) {
        // x < 0x1p-1022 or inf or nan.
        if (bits *% 2 == 0) {
            // __math_divzero(1): -1/0.
            return -std.math.inf(f64);
        }
        if (bits == @as(u64, @bitCast(std.math.inf(f64)))) {
            return x;
        }
        if ((top & 0x8000) != 0 or (top & 0x7ff0) == 0x7ff0) {
            // __math_invalid(x): (x - x) / (x - x), a NaN.
            return std.math.nan(f64);
        }
        // x is subnormal, normalize it.
        bits = @bitCast(x * 0x1p52);
        bits -%= @as(u64, 52) << 52;
    }
    // x = 2^k z; where z is in range [OFF,2*OFF) and exact.
    const off: u64 = 0x3fe6000000000000;
    const tmp = bits -% off;
    const i: usize = @intCast((tmp >> (52 - 6)) % 64);
    const k: i64 = @as(i64, @bitCast(tmp)) >> 52;
    const iz = bits -% (tmp & (@as(u64, 0xfff) << 52));
    const invc = log2_tab[i].a;
    const logc = log2_tab[i].b;
    const z: f64 = @bitCast(iz);
    const kd: f64 = @floatFromInt(k);
    // log2(x) = log2(z/c) + log2(c) + k.
    const r = (z - log2_tab2[i].a - log2_tab2[i].b) * invc;
    const rhi: f64 = @bitCast(@as(u64, @bitCast(r)) & (~@as(u64, 0) << 32));
    const rlo = r - rhi;
    const t1 = rhi * log2_invln2hi;
    const t2 = rlo * log2_invln2hi + r * log2_invln2lo;
    // hi + lo = r/ln2 + log2(c) + k.
    const t3 = kd + logc;
    const hi = t3 + t1;
    const lo = t3 - hi + t1 + t2;
    // log2(r+1) = r/ln2 + r^2*poly(r).
    const r2 = r * r;
    const r4 = r2 * r2;
    const A = log2_poly;
    const p = A[0] + r * A[1] + r2 * (A[2] + r * A[3]) + r4 * (A[4] + r * A[5]);
    return lo + r2 * p + hi;
}

//
// __log2_data.invln2hi and invln2lo of e_log2_data.c: 1/ln(2) split in two.
//
pub const log2_invln2hi: f64 = 0x1.7154765200000p+0;

//
// The low part of 1/ln(2).
//
pub const log2_invln2lo: f64 = 0x1.705fc2eefa200p-33;

//
// __log2_data.poly1 of e_log2_data.c, the polynomial for inputs close to 1.
//
pub const log2_poly1 = [10]f64{
    -0x1.71547652b82fep-1, 0x1.ec709dc3a03f7p-2, -0x1.71547652b7c3fp-2, 0x1.2776c50f05be4p-2,
    -0x1.ec709dd768fe5p-3, 0x1.a61761ec4e736p-3, -0x1.7153fbc64a79bp-3, 0x1.484d154f01b4ap-3,
    -0x1.289e4a72c383cp-3, 0x1.0b32f285aee66p-3,
};

//
// __log2_data.poly of e_log2_data.c, the polynomial of the table's path.
//
pub const log2_poly = [6]f64{
    -0x1.71547652b8339p-1, 0x1.ec709dc3a04bep-2, -0x1.7154764702ffbp-2, 0x1.2776c50034c48p-2,
    -0x1.ec7b328ea92bcp-3, 0x1.a6225e117f92ep-3,
};

//
// One entry of the two log2 tables: { invc, logc } in the first and { chi, clo } in the second.
//
pub const Log2Entry = struct {
    //
    // invc, or chi.
    //
    a: f64,
    //
    // logc, or clo.
    //
    b: f64,
};

//
// __log2_data.tab of e_log2_data.c: for each of the 64 subintervals, 1/c and log2(c), as
// { invc, logc }.
//
pub const log2_tab = [64]Log2Entry{
    .{ .a = 0x1.724286bb1acf8p+0, .b = -0x1.1095feecdb000p-1 },
    .{ .a = 0x1.6e1f766d2cca1p+0, .b = -0x1.08494bd76d000p-1 },
    .{ .a = 0x1.6a13d0e30d48ap+0, .b = -0x1.00143aee8f800p-1 },
    .{ .a = 0x1.661ec32d06c85p+0, .b = -0x1.efec5360b4000p-2 },
    .{ .a = 0x1.623fa951198f8p+0, .b = -0x1.dfdd91ab7e000p-2 },
    .{ .a = 0x1.5e75ba4cf026cp+0, .b = -0x1.cffae0cc79000p-2 },
    .{ .a = 0x1.5ac055a214fb8p+0, .b = -0x1.c043811fda000p-2 },
    .{ .a = 0x1.571ed0f166e1ep+0, .b = -0x1.b0b67323ae000p-2 },
    .{ .a = 0x1.53909590bf835p+0, .b = -0x1.a152f5a2db000p-2 },
    .{ .a = 0x1.5014fed61adddp+0, .b = -0x1.9217f5af86000p-2 },
    .{ .a = 0x1.4cab88e487bd0p+0, .b = -0x1.8304db0719000p-2 },
    .{ .a = 0x1.49539b4334feep+0, .b = -0x1.74189f9a9e000p-2 },
    .{ .a = 0x1.460cbdfafd569p+0, .b = -0x1.6552bb5199000p-2 },
    .{ .a = 0x1.42d664ee4b953p+0, .b = -0x1.56b23a29b1000p-2 },
    .{ .a = 0x1.3fb01111dd8a6p+0, .b = -0x1.483650f5fa000p-2 },
    .{ .a = 0x1.3c995b70c5836p+0, .b = -0x1.39de937f6a000p-2 },
    .{ .a = 0x1.3991c4ab6fd4ap+0, .b = -0x1.2baa1538d6000p-2 },
    .{ .a = 0x1.3698e0ce099b5p+0, .b = -0x1.1d98340ca4000p-2 },
    .{ .a = 0x1.33ae48213e7b2p+0, .b = -0x1.0fa853a40e000p-2 },
    .{ .a = 0x1.30d191985bdb1p+0, .b = -0x1.01d9c32e73000p-2 },
    .{ .a = 0x1.2e025cab271d7p+0, .b = -0x1.e857da2fa6000p-3 },
    .{ .a = 0x1.2b404cf13cd82p+0, .b = -0x1.cd3c8633d8000p-3 },
    .{ .a = 0x1.288b02c7ccb50p+0, .b = -0x1.b26034c14a000p-3 },
    .{ .a = 0x1.25e2263944de5p+0, .b = -0x1.97c1c2f4fe000p-3 },
    .{ .a = 0x1.234563d8615b1p+0, .b = -0x1.7d6023f800000p-3 },
    .{ .a = 0x1.20b46e33eaf38p+0, .b = -0x1.633a71a05e000p-3 },
    .{ .a = 0x1.1e2eefdcda3ddp+0, .b = -0x1.494f5e9570000p-3 },
    .{ .a = 0x1.1bb4a580b3930p+0, .b = -0x1.2f9e424e0a000p-3 },
    .{ .a = 0x1.19453847f2200p+0, .b = -0x1.162595afdc000p-3 },
    .{ .a = 0x1.16e06c0d5d73cp+0, .b = -0x1.f9c9a75bd8000p-4 },
    .{ .a = 0x1.1485f47b7e4c2p+0, .b = -0x1.c7b575bf9c000p-4 },
    .{ .a = 0x1.12358ad0085d1p+0, .b = -0x1.960c60ff48000p-4 },
    .{ .a = 0x1.0fef00f532227p+0, .b = -0x1.64ce247b60000p-4 },
    .{ .a = 0x1.0db2077d03a8fp+0, .b = -0x1.33f78b2014000p-4 },
    .{ .a = 0x1.0b7e6d65980d9p+0, .b = -0x1.0387d1a42c000p-4 },
    .{ .a = 0x1.0953efe7b408dp+0, .b = -0x1.a6f9208b50000p-5 },
    .{ .a = 0x1.07325cac53b83p+0, .b = -0x1.47a954f770000p-5 },
    .{ .a = 0x1.05197e40d1b5cp+0, .b = -0x1.d23a8c50c0000p-6 },
    .{ .a = 0x1.03091c1208ea2p+0, .b = -0x1.16a2629780000p-6 },
    .{ .a = 0x1.0101025b37e21p+0, .b = -0x1.720f8d8e80000p-8 },
    .{ .a = 0x1.fc07ef9caa76bp-1, .b = 0x1.6fe53b1500000p-7 },
    .{ .a = 0x1.f4465d3f6f184p-1, .b = 0x1.11ccce10f8000p-5 },
    .{ .a = 0x1.ecc079f84107fp-1, .b = 0x1.c4dfc8c8b8000p-5 },
    .{ .a = 0x1.e573a99975ae8p-1, .b = 0x1.3aa321e574000p-4 },
    .{ .a = 0x1.de5d6f0bd3de6p-1, .b = 0x1.918a0d08b8000p-4 },
    .{ .a = 0x1.d77b681ff38b3p-1, .b = 0x1.e72e9da044000p-4 },
    .{ .a = 0x1.d0cb5724de943p-1, .b = 0x1.1dcd2507f6000p-3 },
    .{ .a = 0x1.ca4b2dc0e7563p-1, .b = 0x1.476ab03dea000p-3 },
    .{ .a = 0x1.c3f8ee8d6cb51p-1, .b = 0x1.7074377e22000p-3 },
    .{ .a = 0x1.bdd2b4f020c4cp-1, .b = 0x1.98ede8ba94000p-3 },
    .{ .a = 0x1.b7d6c006015cap-1, .b = 0x1.c0db86ad2e000p-3 },
    .{ .a = 0x1.b20366e2e338fp-1, .b = 0x1.e840aafcee000p-3 },
    .{ .a = 0x1.ac57026295039p-1, .b = 0x1.0790ab4678000p-2 },
    .{ .a = 0x1.a6d01bc2731ddp-1, .b = 0x1.1ac056801c000p-2 },
    .{ .a = 0x1.a16d3bc3ff18bp-1, .b = 0x1.2db11d4fee000p-2 },
    .{ .a = 0x1.9c2d14967feadp-1, .b = 0x1.406464ec58000p-2 },
    .{ .a = 0x1.970e4f47c9902p-1, .b = 0x1.52dbe093af000p-2 },
    .{ .a = 0x1.920fb3982bcf2p-1, .b = 0x1.651902050d000p-2 },
    .{ .a = 0x1.8d30187f759f1p-1, .b = 0x1.771d2cdeaf000p-2 },
    .{ .a = 0x1.886e5ebb9f66dp-1, .b = 0x1.88e9c857d9000p-2 },
    .{ .a = 0x1.83c97b658b994p-1, .b = 0x1.9a80155e16000p-2 },
    .{ .a = 0x1.7f405ffc61022p-1, .b = 0x1.abe186ed3d000p-2 },
    .{ .a = 0x1.7ad22181415cap-1, .b = 0x1.bd0f2aea0e000p-2 },
    .{ .a = 0x1.767dcf99eff8cp-1, .b = 0x1.ce0a43dbf4000p-2 },
};

//
// __log2_data.tab2 of e_log2_data.c, the table the build without __FP_FAST_FMA uses: c split
// into its double and the rest, as { chi, clo }.
//
pub const log2_tab2 = [64]Log2Entry{
    .{ .a = 0x1.6200012b90a8ep-1, .b = 0x1.904ab0644b605p-55 },
    .{ .a = 0x1.66000045734a6p-1, .b = 0x1.1ff9bea62f7a9p-57 },
    .{ .a = 0x1.69fffc325f2c5p-1, .b = 0x1.27ecfcb3c90bap-55 },
    .{ .a = 0x1.6e00038b95a04p-1, .b = 0x1.8ff8856739326p-55 },
    .{ .a = 0x1.71fffe09994e3p-1, .b = 0x1.afd40275f82b1p-55 },
    .{ .a = 0x1.7600015590e1p-1, .b = -0x1.2fd75b4238341p-56 },
    .{ .a = 0x1.7a00012655bd5p-1, .b = 0x1.808e67c242b76p-56 },
    .{ .a = 0x1.7e0003259e9a6p-1, .b = -0x1.208e426f622b7p-57 },
    .{ .a = 0x1.81fffedb4b2d2p-1, .b = -0x1.402461ea5c92fp-55 },
    .{ .a = 0x1.860002dfafcc3p-1, .b = 0x1.df7f4a2f29a1fp-57 },
    .{ .a = 0x1.89ffff78c6b5p-1, .b = -0x1.e0453094995fdp-55 },
    .{ .a = 0x1.8e00039671566p-1, .b = -0x1.a04f3bec77b45p-55 },
    .{ .a = 0x1.91fffe2bf1745p-1, .b = -0x1.7fa34400e203cp-56 },
    .{ .a = 0x1.95fffcc5c9fd1p-1, .b = -0x1.6ff8005a0695dp-56 },
    .{ .a = 0x1.9a0003bba4767p-1, .b = 0x1.0f8c4c4ec7e03p-56 },
    .{ .a = 0x1.9dfffe7b92da5p-1, .b = 0x1.e7fd9478c4602p-55 },
    .{ .a = 0x1.a1fffd72efdafp-1, .b = -0x1.a0c554dcdae7ep-57 },
    .{ .a = 0x1.a5fffde04ff95p-1, .b = 0x1.67da98ce9b26bp-55 },
    .{ .a = 0x1.a9fffca5e8d2bp-1, .b = -0x1.284c9b54c13dep-55 },
    .{ .a = 0x1.adfffddad03eap-1, .b = 0x1.812c8ea602e3cp-58 },
    .{ .a = 0x1.b1ffff10d3d4dp-1, .b = -0x1.efaddad27789cp-55 },
    .{ .a = 0x1.b5fffce21165ap-1, .b = 0x1.3cb1719c61237p-58 },
    .{ .a = 0x1.b9fffd950e674p-1, .b = 0x1.3f7d94194cep-56 },
    .{ .a = 0x1.be000139ca8afp-1, .b = 0x1.50ac4215d9bcp-56 },
    .{ .a = 0x1.c20005b46df99p-1, .b = 0x1.beea653e9c1c9p-57 },
    .{ .a = 0x1.c600040b9f7aep-1, .b = -0x1.c079f274a70d6p-56 },
    .{ .a = 0x1.ca0006255fd8ap-1, .b = -0x1.a0b4076e84c1fp-56 },
    .{ .a = 0x1.cdfffd94c095dp-1, .b = 0x1.8f933f99ab5d7p-55 },
    .{ .a = 0x1.d1ffff975d6cfp-1, .b = -0x1.82c08665fe1bep-58 },
    .{ .a = 0x1.d5fffa2561c93p-1, .b = -0x1.b04289bd295f3p-56 },
    .{ .a = 0x1.d9fff9d228b0cp-1, .b = 0x1.70251340fa236p-55 },
    .{ .a = 0x1.de00065bc7e16p-1, .b = -0x1.5011e16a4d80cp-56 },
    .{ .a = 0x1.e200002f64791p-1, .b = 0x1.9802f09ef62ep-55 },
    .{ .a = 0x1.e600057d7a6d8p-1, .b = -0x1.e0b75580cf7fap-56 },
    .{ .a = 0x1.ea00027edc00cp-1, .b = -0x1.c848309459811p-55 },
    .{ .a = 0x1.ee0006cf5cb7cp-1, .b = -0x1.f8027951576f4p-55 },
    .{ .a = 0x1.f2000782b7dccp-1, .b = -0x1.f81d97274538fp-55 },
    .{ .a = 0x1.f6000260c450ap-1, .b = -0x1.071002727ffdcp-59 },
    .{ .a = 0x1.f9fffe88cd533p-1, .b = -0x1.81bdce1fda8bp-58 },
    .{ .a = 0x1.fdfffd50f8689p-1, .b = 0x1.7f91acb918e6ep-55 },
    .{ .a = 0x1.0200004292367p+0, .b = 0x1.b7ff365324681p-54 },
    .{ .a = 0x1.05fffe3e3d668p+0, .b = 0x1.6fa08ddae957bp-55 },
    .{ .a = 0x1.0a0000a85a757p+0, .b = -0x1.7e2de80d3fb91p-58 },
    .{ .a = 0x1.0e0001a5f3fccp+0, .b = -0x1.1823305c5f014p-54 },
    .{ .a = 0x1.11ffff8afbaf5p+0, .b = -0x1.bfabb6680bac2p-55 },
    .{ .a = 0x1.15fffe54d91adp+0, .b = -0x1.d7f121737e7efp-54 },
    .{ .a = 0x1.1a00011ac36e1p+0, .b = 0x1.c000a0516f5ffp-54 },
    .{ .a = 0x1.1e00019c84248p+0, .b = -0x1.082fbe4da5dap-54 },
    .{ .a = 0x1.220000ffe5e6ep+0, .b = -0x1.8fdd04c9cfb43p-55 },
    .{ .a = 0x1.26000269fd891p+0, .b = 0x1.cfe2a7994d182p-55 },
    .{ .a = 0x1.2a00029a6e6dap+0, .b = -0x1.00273715e8bc5p-56 },
    .{ .a = 0x1.2dfffe0293e39p+0, .b = 0x1.b7c39dab2a6f9p-54 },
    .{ .a = 0x1.31ffff7dcf082p+0, .b = 0x1.df1336edc5254p-56 },
    .{ .a = 0x1.35ffff05a8b6p+0, .b = -0x1.e03564ccd31ebp-54 },
    .{ .a = 0x1.3a0002e0eaeccp+0, .b = 0x1.5f0e74bd3a477p-56 },
    .{ .a = 0x1.3e000043bb236p+0, .b = 0x1.c7dcb149d8833p-54 },
    .{ .a = 0x1.4200002d187ffp+0, .b = 0x1.e08afcf2d3d28p-56 },
    .{ .a = 0x1.460000d387cb1p+0, .b = 0x1.20837856599a6p-55 },
    .{ .a = 0x1.4a00004569f89p+0, .b = -0x1.9fa5c904fbcd2p-55 },
    .{ .a = 0x1.4e000043543f3p+0, .b = -0x1.81125ed175329p-56 },
    .{ .a = 0x1.51fffcc027f0fp+0, .b = 0x1.883d8847754dcp-54 },
    .{ .a = 0x1.55ffffd87b36fp+0, .b = -0x1.709e731d02807p-55 },
    .{ .a = 0x1.59ffff21df7bap+0, .b = 0x1.7f79f68727b02p-55 },
    .{ .a = 0x1.5dfffebfc3481p+0, .b = -0x1.180902e30e93ep-54 },
};

//
// The classes __fpclassifyl returns, as musl's math.h numbers them.
//
pub const FP_NAN: c_int = 0;
pub const FP_INFINITE: c_int = 1;
pub const FP_ZERO: c_int = 2;
pub const FP_SUBNORMAL: c_int = 3;
pub const FP_NORMAL: c_int = 4;

//
// musl's __fpclassifyl (src/math/__fpclassifyl.c), which hdr_histogram names through math.h's
// isnan and isinf when it is compiled without optimization, as a debug build of the runtime
// compiles it, since the macros only fold the long double case away when optimized. It is the
// branch for the long double of the processor: x86's 80-bit extended precision, whose
// mantissa's top bit is explicit, and aarch64's 128-bit quadruple precision.
//
pub fn __fpclassifyl(x: c_longdouble) callconv(.c) c_int {
    switch (@typeInfo(c_longdouble).float.bits) {
        80 => {
            const bits: u80 = @bitCast(x);
            const e: u16 = @as(u16, @truncate(bits >> 64)) & 0x7fff;
            const m: u64 = @truncate(bits);
            const msb = m >> 63;
            if (e == 0 and msb == 0) {
                return if (m != 0) FP_SUBNORMAL else FP_ZERO;
            }
            if (e == 0x7fff) {
                // The x86 variant of 80-bit extended precision only admits one representation
                // of each infinity, with the mantissa msb necessarily set. The version with it
                // clear is invalid/nan.
                if (msb == 0) return FP_NAN;
                return if (m << 1 != 0) FP_NAN else FP_INFINITE;
            }
            if (msb == 0) return FP_NAN;
            return FP_NORMAL;
        },
        128 => {
            const bits: u128 = @bitCast(x);
            const e: u16 = @as(u16, @truncate(bits >> 112)) & 0x7fff;
            const rest = bits & ((@as(u128, 1) << 112) - 1);
            if (e == 0) return if (rest != 0) FP_SUBNORMAL else FP_ZERO;
            if (e == 0x7fff) return if (rest != 0) FP_NAN else FP_INFINITE;
            return FP_NORMAL;
        },
        64 => return fpclassify_double(@floatCast(x)),
        else => @compileError("__fpclassifyl has no branch for this long double"),
    }
}

//
// musl's __fpclassify (src/math/__fpclassify.c), which its __fpclassifyl calls where long double
// is double.
//
fn fpclassify_double(x: f64) c_int {
    const bits: u64 = @bitCast(x);
    const e: u64 = (bits >> 52) & 0x7ff;
    if (e == 0) return if (bits << 1 != 0) FP_SUBNORMAL else FP_ZERO;
    if (e == 0x7ff) return if (bits << 12 != 0) FP_NAN else FP_INFINITE;
    return FP_NORMAL;
}

comptime {
    if (builtin.os.tag == .freestanding) {
        @export(&malloc, .{ .name = "malloc", .visibility = .hidden });
        @export(&calloc, .{ .name = "calloc", .visibility = .hidden });
        @export(&free, .{ .name = "free", .visibility = .hidden });
        @export(&exit, .{ .name = "exit", .visibility = .hidden });
        @export(&log2, .{ .name = "log2", .visibility = .hidden });
        @export(&__fpclassifyl, .{ .name = "__fpclassifyl", .visibility = .hidden });
    }
}

test {
    _ = @import("libc.test.zig");
}
