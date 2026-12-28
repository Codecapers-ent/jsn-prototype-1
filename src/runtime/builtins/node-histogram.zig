//
// Implements node:internal/histogram in Zig, translated from node v26.15.0: the JavaScript of
// lib/internal/histogram.js (the Histogram, RecordableHistogram and SlidingWindowHistogram
// classes, ClonedHistogram, ClonedRecordableHistogram, createRecordableHistogram,
// validateHistogramOptions, createHistogram, createSlidingWindowHistogram, importHistogram and
// isHistogram), and the native histogram it wraps, translated from src/histogram.cc and
// src/histogram-inl.h: the Histogram class with its statistics, tests, QRDE and CBOR export,
// and the binding classes internalBinding('performance') gives, HistogramBase (`Histogram`),
// SlidingWindowHistogram, IntervalHistogram and IterationHistogram, with createELDHistogram
// of src/node_perf.cc, which node:perf_hooks' monitorEventLoopDelay calls.
//
// The counting is HdrHistogram_c 0.12.0, the release node bundles in deps/histogram, linked
// unmodified (build.zig's link_hdr_histogram); this file declares the part of its header it
// calls. node's Histogram is shared between handles through a shared_ptr; here it is
// reference counted, each binding handle holding one reference in a native resource. node's
// RwLock is left out: the runtime is single-threaded, so no lock is ever contended. The
// QRDE job runs its DoThreadPoolWork when it is scheduled and its AfterThreadPoolWork from an
// immediate, as node-zlib-binding.zig runs zlib's work, since the runtime has no thread pool.
//
// Not translated yet: markTransferMode of internal/worker/js_transferable.js, which node-clone
// has to read (see docs/faithful-port-audit.md), so the histograms carry no transfer mode; the
// HandleWrap methods (close, ref, unref, hasRef, getAsyncId) of the event loop delay handles;
// and IterationHistogram's recording, which needs prepare and check hooks and
// uv_backend_timeout in event-loop.zig. docs/perf-hooks.md explains the module.
//

const std = @import("std");
const builtin = @import("builtin");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const native_resource = @import("../native-resource.zig");
const node_crypto = @import("node-crypto.zig");
const node_errors = @import("node-errors.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_object = @import("../typed-array-object.zig");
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
// The names node:internal/histogram exports, in the order module.exports holds them.
//
pub const export_names = [_][]const u8{
    "Histogram",
    "RecordableHistogram",
    "SlidingWindowHistogram",
    "ClonedHistogram",
    "ClonedRecordableHistogram",
    "isHistogram",
    "kDestroy",
    "kHandle",
    "kMaxInt64",
    "kSkipThrow",
    "createHistogram",
    "createSlidingWindowHistogram",
    "importHistogram",
    "validateHistogramOptions",
};

// ------------------------------------------------------------------------------------------
// HdrHistogram_c, deps/histogram/include/hdr/hdr_histogram.h
// ------------------------------------------------------------------------------------------

//
// struct hdr_histogram, as hdr_histogram.h lays it out: node's code reads and writes its
// fields directly, so the layout must be the C one.
//
pub const HdrHistogram = extern struct {
    //
    // The lowest value the histogram tells apart from zero.
    //
    lowest_discernible_value: i64,
    //
    // The highest value it can record.
    //
    highest_trackable_value: i64,
    //
    // The power of two of the lowest value's bucket width.
    //
    unit_magnitude: i32,
    //
    // The significant figures each count keeps.
    //
    significant_figures: i32,
    //
    // The power of two of half the sub-buckets in a bucket.
    //
    sub_bucket_half_count_magnitude: i32,
    //
    // Half the sub-buckets in a bucket.
    //
    sub_bucket_half_count: i32,
    //
    // The mask that picks the sub-bucket bits of a value.
    //
    sub_bucket_mask: i64,
    //
    // The sub-buckets in a bucket.
    //
    sub_bucket_count: i32,
    //
    // The buckets.
    //
    bucket_count: i32,
    //
    // The lowest recorded value, INT64_MAX while none is.
    //
    min_value: i64,
    //
    // The highest recorded value, 0 while none is.
    //
    max_value: i64,
    //
    // The rotation of the counts, always 0 for a histogram node makes.
    //
    normalizing_index_offset: i32,
    //
    // The ratio the logging code scales values by, 1 for node's histograms.
    //
    conversion_ratio: f64,
    //
    // The length of `counts`.
    //
    counts_len: i32,
    //
    // The sum of the counts.
    //
    total_count: i64,
    //
    // The count of each sub-bucket.
    //
    counts: [*]i64,
};

//
// struct hdr_iter_percentiles: the state of a percentile iteration.
//
pub const HdrIterPercentiles = extern struct {
    //
    // Whether the last recorded value was reached.
    //
    seen_last_value: bool,
    //
    // The steps per halving of the distance to 100%.
    //
    ticks_per_half_distance: i32,
    //
    // The percentile the iteration goes to next.
    //
    percentile_to_iterate_to: f64,
    //
    // The percentile of the current step.
    //
    percentile: f64,
};

//
// struct hdr_iter_recorded: the state of a recorded-values iteration.
//
pub const HdrIterRecorded = extern struct {
    //
    // The count this step added.
    //
    count_added_in_this_iteration_step: i64,
};

//
// struct hdr_iter_linear: the state of a linear iteration.
//
pub const HdrIterLinear = extern struct {
    //
    // The width of each step.
    //
    value_units_per_bucket: i64,
    //
    // The count this step added.
    //
    count_added_in_this_iteration_step: i64,
    //
    // The value the next step ends at.
    //
    next_value_reporting_level: i64,
    //
    // The lowest value equivalent to that end.
    //
    next_value_reporting_level_lowest_equivalent: i64,
};

//
// struct hdr_iter_log: the state of a logarithmic iteration.
//
pub const HdrIterLog = extern struct {
    //
    // The factor each step grows by.
    //
    log_base: f64,
    //
    // The count this step added.
    //
    count_added_in_this_iteration_step: i64,
    //
    // The value the next step ends at.
    //
    next_value_reporting_level: i64,
    //
    // The lowest value equivalent to that end.
    //
    next_value_reporting_level_lowest_equivalent: i64,
};

//
// The union of the iterations' own states in struct hdr_iter.
//
pub const HdrIterSpecifics = extern union {
    //
    // A percentile iteration's state.
    //
    percentiles: HdrIterPercentiles,
    //
    // A recorded-values iteration's state.
    //
    recorded: HdrIterRecorded,
    //
    // A linear iteration's state.
    //
    linear: HdrIterLinear,
    //
    // A logarithmic iteration's state.
    //
    log: HdrIterLog,
};

//
// struct hdr_iter, the iterator every walk over the counts uses.
//
pub const HdrIter = extern struct {
    //
    // The histogram walked.
    //
    h: *const HdrHistogram,
    //
    // The raw index into the counts.
    //
    counts_index: i32,
    //
    // The total count when the iteration began.
    //
    total_count: i64,
    //
    // The count at the current index.
    //
    count: i64,
    //
    // The counts up to and including the current index.
    //
    cumulative_count: i64,
    //
    // The value of the current index.
    //
    value: i64,
    //
    // The highest value equivalent to it.
    //
    highest_equivalent_value: i64,
    //
    // The lowest value equivalent to it.
    //
    lowest_equivalent_value: i64,
    //
    // The middle of its equivalent range.
    //
    median_equivalent_value: i64,
    //
    // The value the step began at.
    //
    value_iterated_from: i64,
    //
    // The value the step ends at.
    //
    value_iterated_to: i64,
    //
    // The iteration's own state.
    //
    specifics: HdrIterSpecifics,
    //
    // The step function hdr_iter_next calls.
    //
    _next_fp: ?*const fn (*HdrIter) callconv(.c) bool,
};

//
// The functions of hdr_histogram.h node's histogram calls, from the HdrHistogram_c library.
//
pub const hdr = struct {
    pub extern fn hdr_init(lowest: i64, highest: i64, significant_figures: c_int, result: *?*HdrHistogram) c_int;
    pub extern fn hdr_close(h: *HdrHistogram) void;
    pub extern fn hdr_reset(h: *HdrHistogram) void;
    pub extern fn hdr_get_memory_size(h: *HdrHistogram) usize;
    pub extern fn hdr_record_value(h: *HdrHistogram, value: i64) bool;
    pub extern fn hdr_record_corrected_value(h: *HdrHistogram, value: i64, expected_interval: i64) bool;
    pub extern fn hdr_add(h: *HdrHistogram, from: *const HdrHistogram) i64;
    pub extern fn hdr_min(h: *const HdrHistogram) i64;
    pub extern fn hdr_max(h: *const HdrHistogram) i64;
    pub extern fn hdr_value_at_percentile(h: *const HdrHistogram, percentile: f64) i64;
    pub extern fn hdr_value_at_percentiles(h: *const HdrHistogram, percentiles: [*]const f64, values: [*]i64, length: usize) c_int;
    pub extern fn hdr_stddev(h: *const HdrHistogram) f64;
    pub extern fn hdr_mean(h: *const HdrHistogram) f64;
    pub extern fn hdr_count_at_value(h: *const HdrHistogram, value: i64) i64;
    pub extern fn hdr_iter_init(iter: *HdrIter, h: *const HdrHistogram) void;
    pub extern fn hdr_iter_percentile_init(iter: *HdrIter, h: *const HdrHistogram, ticks_per_half_distance: i32) void;
    pub extern fn hdr_iter_recorded_init(iter: *HdrIter, h: *const HdrHistogram) void;
    pub extern fn hdr_iter_linear_init(iter: *HdrIter, h: *const HdrHistogram, value_units_per_bucket: i64) void;
    pub extern fn hdr_iter_log_init(iter: *HdrIter, h: *const HdrHistogram, value_units_first_bucket: i64, log_base: f64) void;
    pub extern fn hdr_iter_next(iter: *HdrIter) bool;
    pub extern fn hdr_size_of_equivalent_value_range(h: *const HdrHistogram, value: i64) i64;
    pub extern fn hdr_median_equivalent_value(h: *const HdrHistogram, value: i64) i64;
    pub extern fn hdr_reset_internal_counters(h: *HdrHistogram) void;
};

// ------------------------------------------------------------------------------------------
// The C library's math functions node's histogram calls, which the runtime supplies.
// ------------------------------------------------------------------------------------------

//
// C's exp: e to the power `y`, rounded once to the nearest double, as glibc's exp, which node
// calls, is in all but the rarest cases. It works in 128-bit floats: `y` less the nearest
// multiple of ln 2, then the Taylor series, then the power of two back.
//
pub fn c_exp(y: f64) f64 {
    if (std.math.isNan(y)) {
        return y;
    }
    if (y < -800) {
        return 0;
    }
    if (y > 800) {
        return std.math.inf(f64);
    }
    const ln2: f128 = 0.693147180559945309417232121458176568075500134360255254120680009;
    const wide: f128 = y;
    const k = @round(wide / ln2);
    const r = wide - k * ln2;
    var term: f128 = 1;
    var sum: f128 = 1;
    var n: f128 = 1;
    while (n < 40) : (n += 1) {
        term = term * r / n;
        sum += term;
    }
    return @floatCast(std.math.ldexp(sum, @as(i32, @intFromFloat(k))));
}

//
// C's pow for HdrHistogram_c, which calls it only for powers of two (pow(2, n) in
// hdr_calculate_bucket_config and the percentile iterator), which every pow gives exactly. The
// runtime image has no C library, so it is exported to the image under its C name, as
// libc.zig exports the functions brotli and zstd call; a unit test binary takes the host's.
//
pub fn c_pow(x: f64, y: f64) callconv(.c) f64 {
    return std.math.pow(f64, x, y);
}

//
// The C library's fprintf and snprintf, which HdrHistogram_c's hdr_percentiles_print and its
// line formatting call. node never calls those, and the runtime has no C stdio for them, so the
// image links these weak stand-ins, which trap if ever reached; the linker needs a definition
// for every symbol the library's object names, even in sections it drops.
//
pub fn c_stdio_unavailable() callconv(.c) c_int {
    @trap();
}

comptime {
    if (builtin.os.tag == .freestanding) {
        @export(&c_pow, .{ .name = "pow", .visibility = .hidden });
        @export(&c_stdio_unavailable, .{ .name = "fprintf", .linkage = .weak, .visibility = .hidden });
        @export(&c_stdio_unavailable, .{ .name = "snprintf", .linkage = .weak, .visibility = .hidden });
    }
}

//
// The coefficients of glibc's sysdeps/ieee754/dbl-64/s_erf.c.
//
const erf_coefficients = struct {
    const erx = 8.45062911510467529297e-01;
    const pp = [_]f64{ 1.28379167095512558561e-01, -3.25042107247001499370e-01, -2.84817495755985104766e-02, -5.77027029648944159157e-03, -2.37630166566501626084e-05 };
    const qq = [_]f64{ 0.0, 3.97917223959155352819e-01, 6.50222499887672944485e-02, 5.08130628187576562776e-03, 1.32494738004321644526e-04, -3.96022827877536812320e-06 };
    const pa = [_]f64{ -2.36211856075265944077e-03, 4.14856118683748331666e-01, -3.72207876035701323847e-01, 3.18346619901161753674e-01, -1.10894694282396677476e-01, 3.54783043256182359371e-02, -2.16637559486879084300e-03 };
    const qa = [_]f64{ 0.0, 1.06420880400844228286e-01, 5.40397917702171048937e-01, 7.18286544141962662868e-02, 1.26171219808761642112e-01, 1.36370839120290507362e-02, 1.19844998467991074170e-02 };
    const ra = [_]f64{ -9.86494403484714822705e-03, -6.93858572707181764372e-01, -1.05586262253232909814e+01, -6.23753324503260060396e+01, -1.62396669462573470355e+02, -1.84605092906711035994e+02, -8.12874355063065934246e+01, -9.81432934416914548592e+00 };
    const sa = [_]f64{ 0.0, 1.96512716674392571292e+01, 1.37657754143519042600e+02, 4.34565877475229228821e+02, 6.45387271733267880336e+02, 4.29008140027567833386e+02, 1.08635005541779435134e+02, 6.57024977031928170135e+00, -6.04244152148580987438e-02 };
    const rb = [_]f64{ -9.86494292470009928597e-03, -7.99283237680523006574e-01, -1.77579549177547519889e+01, -1.60636384855821916062e+02, -6.37566443368389627722e+02, -1.02509513161107724954e+03, -4.83519191608651397019e+02 };
    const sb = [_]f64{ 0.0, 3.03380607434824582924e+01, 3.25792512996573918826e+02, 1.53672958608443695994e+03, 3.19985821950859553908e+03, 2.55305040643316442583e+03, 4.74528541206955367215e+02, -2.24409524465858183362e+01 };
};

//
// C's erfc, translated from __erfc of glibc's sysdeps/ieee754/dbl-64/s_erf.c, the C library
// node's Linux builds call.
//
pub fn c_erfc(given: f64) f64 {
    const k = erf_coefficients;
    const tiny = 1e-300;
    var x = given;
    const hx: i32 = @bitCast(@as(u32, @truncate(@as(u64, @bitCast(x)) >> 32)));
    const ix = hx & 0x7fffffff;
    if (ix >= 0x7ff00000) {
        return @as(f64, @floatFromInt((@as(u32, @bitCast(hx)) >> 31) << 1)) + 1.0 / x;
    }
    if (ix < 0x3feb0000) {
        if (ix < 0x3c700000) return 1.0 - x;
        const z = x * x;
        const r1 = k.pp[0] + z * k.pp[1];
        const z2 = z * z;
        const r2 = k.pp[2] + z * k.pp[3];
        const z4 = z2 * z2;
        const s1 = 1.0 + z * k.qq[1];
        const s2 = k.qq[2] + z * k.qq[3];
        const s3 = k.qq[4] + z * k.qq[5];
        const r = r1 + z2 * r2 + z4 * k.pp[4];
        const s = s1 + z2 * s2 + z4 * s3;
        const y = r / s;
        if (hx < 0x3fd00000) {
            return 1.0 - (x + x * y);
        }
        var t = x * y;
        t += (x - 0.5);
        return 0.5 - t;
    }
    if (ix < 0x3ff40000) {
        const s = @abs(x) - 1.0;
        const P1 = k.pa[0] + s * k.pa[1];
        const s2 = s * s;
        const Q1 = 1.0 + s * k.qa[1];
        const s4 = s2 * s2;
        const P2 = k.pa[2] + s * k.pa[3];
        const s6 = s4 * s2;
        const Q2 = k.qa[2] + s * k.qa[3];
        const P3 = k.pa[4] + s * k.pa[5];
        const Q3 = k.qa[4] + s * k.qa[5];
        const P4 = k.pa[6];
        const Q4 = k.qa[6];
        const P = P1 + s2 * P2 + s4 * P3 + s6 * P4;
        const Q = Q1 + s2 * Q2 + s4 * Q3 + s6 * Q4;
        if (hx >= 0) {
            const z = 1.0 - k.erx;
            return z - P / Q;
        }
        const z = k.erx + P / Q;
        return 1.0 + z;
    }
    if (ix < 0x403c0000) {
        x = @abs(x);
        const s = 1.0 / (x * x);
        var R: f64 = undefined;
        var S: f64 = undefined;
        if (ix < 0x4006DB6D) {
            const R1 = k.ra[0] + s * k.ra[1];
            const s2 = s * s;
            const S1 = 1.0 + s * k.sa[1];
            const s4 = s2 * s2;
            const R2 = k.ra[2] + s * k.ra[3];
            const s6 = s4 * s2;
            const S2 = k.sa[2] + s * k.sa[3];
            const s8 = s4 * s4;
            const R3 = k.ra[4] + s * k.ra[5];
            const S3 = k.sa[4] + s * k.sa[5];
            const R4 = k.ra[6] + s * k.ra[7];
            const S4 = k.sa[6] + s * k.sa[7];
            R = R1 + s2 * R2 + s4 * R3 + s6 * R4;
            S = S1 + s2 * S2 + s4 * S3 + s6 * S4 + s8 * k.sa[8];
        } else {
            if (hx < 0 and ix >= 0x40180000) return 2.0 - tiny;
            const R1 = k.rb[0] + s * k.rb[1];
            const s2 = s * s;
            const S1 = 1.0 + s * k.sb[1];
            const s4 = s2 * s2;
            const R2 = k.rb[2] + s * k.rb[3];
            const s6 = s4 * s2;
            const S2 = k.sb[2] + s * k.sb[3];
            const R3 = k.rb[4] + s * k.rb[5];
            const S3 = k.sb[4] + s * k.sb[5];
            const S4 = k.sb[6] + s * k.sb[7];
            R = R1 + s2 * R2 + s4 * R3 + s6 * k.rb[6];
            S = S1 + s2 * S2 + s4 * S3 + s6 * S4;
        }
        // SET_LOW_WORD(z, 0)
        const z: f64 = @bitCast(@as(u64, @bitCast(x)) & 0xffffffff_00000000);
        const r = c_exp(-z * z - 0.5625) * c_exp((z - x) * (z + x) + R / S);
        if (hx > 0) return r / x;
        return 2.0 - r / x;
    }
    if (hx > 0) return tiny * tiny;
    return 2.0 - tiny;
}

//
// C's lgamma for a positive argument, translated from __ieee754_lgamma_r of glibc's
// sysdeps/ieee754/dbl-64/e_lgamma_r.c, the C library node's Linux builds call. node's
// histogram only gives it beta shapes, which are above zero, so glibc's negative branches,
// sin_pi and __lgamma_neg, are not reached and not translated.
//
pub fn c_lgamma(given: f64) f64 {
    assert(!(given < 0));
    const a0 = 7.72156649015328655494e-02;
    const a1 = 3.22467033424113591611e-01;
    const a2 = 6.73523010531292681824e-02;
    const a3 = 2.05808084325167332806e-02;
    const a4 = 7.38555086081402883957e-03;
    const a5 = 2.89051383673415629091e-03;
    const a6 = 1.19270763183362067845e-03;
    const a7 = 5.10069792153511336608e-04;
    const a8 = 2.20862790713908385557e-04;
    const a9 = 1.08011567247583939954e-04;
    const a10 = 2.52144565451257326939e-05;
    const a11 = 4.48640949618915160150e-05;
    const tc = 1.46163214496836224576e+00;
    const tf = -1.21486290535849611461e-01;
    const tt = -3.63867699703950536541e-18;
    const t0 = 4.83836122723810047042e-01;
    const t1 = -1.47587722994593911752e-01;
    const t2 = 6.46249402391333854778e-02;
    const t3 = -3.27885410759859649565e-02;
    const t4 = 1.79706750811820387126e-02;
    const t5 = -1.03142241298341437450e-02;
    const t6 = 6.10053870246291332635e-03;
    const t7 = -3.68452016781138256760e-03;
    const t8 = 2.25964780900612472250e-03;
    const t9 = -1.40346469989232843813e-03;
    const t10 = 8.81081882437654011382e-04;
    const t11 = -5.38595305356740546715e-04;
    const t12 = 3.15632070903625950361e-04;
    const t13 = -3.12754168375120860518e-04;
    const t14 = 3.35529192635519073543e-04;
    const u_0 = -7.72156649015328655494e-02;
    const u_1 = 6.32827064025093366517e-01;
    const u_2 = 1.45492250137234768737e+00;
    const u_3 = 9.77717527963372745603e-01;
    const u_4 = 2.28963728064692451092e-01;
    const u_5 = 1.33810918536787660377e-02;
    const v1 = 2.45597793713041134822e+00;
    const v2 = 2.12848976379893395361e+00;
    const v3 = 7.69285150456672783825e-01;
    const v4 = 1.04222645593369134254e-01;
    const v5 = 3.21709242282423911810e-03;
    const s0 = -7.72156649015328655494e-02;
    const s1 = 2.14982415960608852501e-01;
    const s2 = 3.25778796408930981787e-01;
    const s3 = 1.46350472652464452805e-01;
    const s4 = 2.66422703033638609560e-02;
    const s5 = 1.84028451407337715652e-03;
    const s6 = 3.19475326584100867617e-05;
    const r1 = 1.39200533467621045958e+00;
    const r2 = 7.21935547567138069525e-01;
    const r3 = 1.71933865632803078993e-01;
    const r4 = 1.86459191715652901344e-02;
    const r5 = 7.77942496381893596434e-04;
    const r6 = 7.32668430744625636189e-06;
    const w0 = 4.18938533204672725052e-01;
    const w1 = 8.33333333333329678849e-02;
    const w2 = -2.77777777728775536470e-03;
    const w3 = 7.93650558643019558500e-04;
    const w4 = -5.95187557450339963135e-04;
    const w5 = 8.36339918996282139126e-04;
    const w6 = -1.63092934096575273989e-03;
    const x = given;
    const bits: u64 = @bitCast(x);
    const ix: u32 = @truncate((bits >> 32) & 0x7fffffff);
    const lx: u32 = @truncate(bits);
    if (ix >= 0x7ff00000) {
        return x * x;
    }
    if ((ix | lx) == 0) {
        return 1.0 / @abs(x);
    }
    if (ix < 0x3b900000) {
        return -@log(x);
    }
    var r: f64 = undefined;
    if ((ix == 0x3ff00000 or ix == 0x40000000) and @as(u32, @truncate(bits)) == 0) {
        r = 0;
    } else if (ix < 0x40000000) {
        var y: f64 = undefined;
        var i: u32 = undefined;
        if (ix <= 0x3feccccc) {
            r = -@log(x);
            if (ix >= 0x3FE76944) {
                y = 1.0 - x;
                i = 0;
            } else if (ix >= 0x3FCDA661) {
                y = x - (tc - 1.0);
                i = 1;
            } else {
                y = x;
                i = 2;
            }
        } else {
            r = 0.0;
            if (ix >= 0x3FFBB4C3) {
                y = 2.0 - x;
                i = 0;
            } else if (ix >= 0x3FF3B4C4) {
                y = x - tc;
                i = 1;
            } else {
                y = x - 1.0;
                i = 2;
            }
        }
        switch (i) {
            0 => {
                const z = y * y;
                const p1 = a0 + z * (a2 + z * (a4 + z * (a6 + z * (a8 + z * a10))));
                const p2 = z * (a1 + z * (a3 + z * (a5 + z * (a7 + z * (a9 + z * a11)))));
                const p = y * p1 + p2;
                r += (p - 0.5 * y);
            },
            1 => {
                const z = y * y;
                const w = z * y;
                const p1 = t0 + w * (t3 + w * (t6 + w * (t9 + w * t12)));
                const p2 = t1 + w * (t4 + w * (t7 + w * (t10 + w * t13)));
                const p3 = t2 + w * (t5 + w * (t8 + w * (t11 + w * t14)));
                const p = z * p1 - (tt - w * (p2 + y * p3));
                r += tf + p;
            },
            else => {
                const p1 = y * (u_0 + y * (u_1 + y * (u_2 + y * (u_3 + y * (u_4 + y * u_5)))));
                const p2 = 1.0 + y * (v1 + y * (v2 + y * (v3 + y * (v4 + y * v5))));
                r += -0.5 * y + p1 / p2;
            },
        }
    } else if (ix < 0x40200000) {
        const i: i32 = @intFromFloat(x);
        const y = x - @as(f64, @floatFromInt(i));
        const p = y * (s0 + y * (s1 + y * (s2 + y * (s3 + y * (s4 + y * (s5 + y * s6))))));
        const q = 1.0 + y * (r1 + y * (r2 + y * (r3 + y * (r4 + y * (r5 + y * r6)))));
        r = 0.5 * y + p / q;
        var z: f64 = 1.0;
        if (i >= 3) {
            if (i >= 7) z *= y + 6.0;
            if (i >= 6) z *= y + 5.0;
            if (i >= 5) z *= y + 4.0;
            if (i >= 4) z *= y + 3.0;
            z *= y + 2.0;
            r += @log(z);
        }
    } else if (ix < 0x43900000) {
        const t = @log(x);
        const z = 1.0 / x;
        const y = z * z;
        const w = w0 + z * (w1 + y * (w2 + y * (w3 + y * (w4 + y * (w5 + y * w6)))));
        r = (x - 0.5) * (t - 1.0) + w;
    } else {
        r = x * (@log(x) - 1.0);
    }
    return r;
}

//
// static_cast<int64_t>(double) as node's compiled binary does it for a value out of range:
// x86_64's cvttsd2si gives INT64_MIN for any value out of range and for NaN, and aarch64's
// fcvtzs saturates and gives 0 for NaN.
//
pub fn to_int64(given: f64) i64 {
    const low: f64 = -9223372036854775808.0;
    if (builtin.cpu.arch == .aarch64) {
        if (std.math.isNan(given)) return 0;
        if (given >= -low) return std.math.maxInt(i64);
        if (given <= low) return std.math.minInt(i64);
        return @intFromFloat(given);
    }
    if (std.math.isNan(given) or given >= -low or given < low) {
        return std.math.minInt(i64);
    }
    return @intFromFloat(given);
}

// ------------------------------------------------------------------------------------------
// class Histogram (src/histogram.h, src/histogram.cc, src/histogram-inl.h)
// ------------------------------------------------------------------------------------------

//
// Histogram::Options: the layout and moving average settings of a histogram.
//
pub const Options = struct {
    //
    // The lowest discernible value.
    //
    lowest: i64 = 1,
    //
    // The highest trackable value.
    //
    highest: i64 = std.math.maxInt(i64),
    //
    // The significant figures, kDefaultHistogramFigures by default.
    //
    figures: i32 = 3,
    //
    // The EWMA half-life in samples, 0 for no moving averages.
    //
    half_life: f64 = 0,
    //
    // The SLO threshold the error rate counts values above, 0 for none.
    //
    threshold: i64 = 0,
};

//
// Histogram::RecordedBucket: one recorded bucket of a snapshot.
//
pub const RecordedBucket = struct {
    //
    // The middle of the bucket's equivalent range.
    //
    value: f64,
    //
    // The width of that range.
    //
    resolution: f64,
    //
    // The values recorded in it.
    //
    count: i64,
    //
    // The values recorded in it and every bucket below.
    //
    cumulative_count: i64,
};

//
// Histogram::RecordedSnapshot, shared through a reference count as node shares it through a
// shared_ptr: the recorded buckets and the total count.
//
pub const RecordedSnapshot = struct {
    //
    // The recorded buckets, lowest first.
    //
    buckets: std.ArrayList(RecordedBucket) = .empty,
    //
    // The values recorded.
    //
    total_count: i64 = 0,
    //
    // The references held.
    //
    references: usize = 1,

    //
    // Makes an empty snapshot with one reference.
    //
    pub fn create(rt: *Runtime) *RecordedSnapshot {
        const gpa = runtime_state.system_allocator(rt);
        const made = gpa.create(RecordedSnapshot) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        made.* = .{};
        return made;
    }

    //
    // Takes one more reference.
    //
    pub fn retain(self: *RecordedSnapshot) *RecordedSnapshot {
        self.references += 1;
        return self;
    }

    //
    // Gives back one reference, freeing the snapshot with the last.
    //
    pub fn release(self: *RecordedSnapshot, rt: *Runtime) void {
        assert(self.references > 0);
        self.references -= 1;
        if (self.references > 0) return;
        const gpa = runtime_state.system_allocator(rt);
        self.buckets.deinit(gpa);
        gpa.destroy(self);
    }
};

//
// Histogram::RecordedSnapshotSource: what a QRDE job builds its snapshot from, a copy of the
// counts or a snapshot already made.
//
pub const RecordedSnapshotSource = struct {
    //
    // A copy of the histogram's counts, owned by the source.
    //
    histogram: ?*HdrHistogram = null,
    //
    // A snapshot already made, one reference owned by the source.
    //
    snapshot: ?*RecordedSnapshot = null,
    //
    // The histogram's mutation generation when the source was taken.
    //
    generation: u64 = 0,
    //
    // Whether the snapshot came from the cache.
    //
    cache_hit: bool = false,
};

//
// Histogram::DiffError: why Diff gave no histogram.
//
pub const DiffError = enum { none, out_of_memory, incompatible, reset, not_earlier };

//
// Histogram::MeanCIResult.
//
pub const MeanCIResult = struct { mean: f64, lower: f64, upper: f64 };

//
// Histogram::WelchTestResult.
//
pub const WelchTestResult = struct { t_statistic: f64, degrees_of_freedom: f64, p_value: f64, ci_lower: f64, ci_upper: f64 };

//
// Histogram::MannWhitneyResult.
//
pub const MannWhitneyResult = struct { u_statistic: f64, z_score: f64, p_value: f64 };

//
// Histogram::PercentileCIResult.
//
pub const PercentileCIResult = struct { value: i64, lower: i64, upper: i64 };

//
// node's Histogram: an hdr_histogram with the values it could not record, the time of the
// last RecordDelta, how often values were removed, the moving averages and the QRDE snapshot
// cache. It is shared by reference count between the handles that hold it.
//
pub const Histogram = struct {
    //
    // The counts, from hdr_init.
    //
    histogram: *HdrHistogram,
    //
    // The time of the last RecordDelta, 0 before the first.
    //
    prev: u64 = 0,
    //
    // The values that could not be recorded.
    //
    exceeds: usize = 0,
    //
    // How often values were removed by Reset or Subtract.
    //
    reset_count: u64 = 0,
    //
    // The EWMA weight of each new value, 0 when EWMA is off.
    //
    ewma_alpha: f64 = 0,
    //
    // The moving average.
    //
    ewma_mean: f64 = 0,
    //
    // The moving variance.
    //
    ewma_variance: f64 = 0,
    //
    // Whether a value has been folded into the moving averages.
    //
    ewma_initialized: bool = false,
    //
    // The SLO threshold, 0 for none.
    //
    threshold: i64 = 0,
    //
    // The moving share of values above the threshold.
    //
    ewma_error_rate: f64 = 0,
    //
    // A count of the changes, which tells a cached snapshot is stale.
    //
    mutation_generation: u64 = 0,
    //
    // The cached QRDE snapshot, one reference held.
    //
    recorded_snapshot_cache: ?*RecordedSnapshot = null,
    //
    // The references held, the shared_ptr's use count.
    //
    references: usize = 1,

    //
    // Histogram::Histogram: takes the counts and works out the EWMA weight from the half-life.
    //
    pub fn init(rt: *Runtime, histogram: *HdrHistogram, options: Options) *Histogram {
        const gpa = runtime_state.system_allocator(rt);
        const made = gpa.create(Histogram) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        made.* = .{ .histogram = histogram };
        // alpha = 1 - 2^(-1/halfLife). With halfLife <= 0, EWMA is disabled.
        if (options.half_life > 0) {
            made.ewma_alpha = 1.0 - c_exp(-@log(@as(f64, 2.0)) / options.half_life);
        }
        made.threshold = options.threshold;
        return made;
    }

    //
    // Histogram::Create: null when hdr_init refuses the options.
    //
    pub fn create(rt: *Runtime, options: Options) ?*Histogram {
        var histogram: ?*HdrHistogram = null;
        if (hdr.hdr_init(options.lowest, options.highest, options.figures, &histogram) != 0) {
            return null;
        }
        return init(rt, histogram.?, options);
    }

    //
    // Takes one more reference.
    //
    pub fn retain(self: *Histogram) *Histogram {
        self.references += 1;
        return self;
    }

    //
    // Gives back one reference, closing the counts and freeing the histogram with the last.
    //
    pub fn release(self: *Histogram, rt: *Runtime) void {
        assert(self.references > 0);
        self.references -= 1;
        if (self.references > 0) return;
        if (self.recorded_snapshot_cache) |cache| cache.release(rt);
        hdr.hdr_close(self.histogram);
        runtime_state.system_allocator(rt).destroy(self);
    }

    //
    // CreateWithSameLayout: a new, empty histogram with this one's layout.
    //
    pub fn create_with_same_layout(self: *const Histogram, rt: *Runtime) ?*Histogram {
        var histogram: ?*HdrHistogram = null;
        if (hdr.hdr_init(
            self.histogram.lowest_discernible_value,
            self.histogram.highest_trackable_value,
            self.histogram.significant_figures,
            &histogram,
        ) != 0) {
            return null;
        }
        return init(rt, histogram.?, .{});
    }

    //
    // Histogram::Clone: a copy of the recorded and statistical state, without the snapshot
    // cache.
    //
    pub fn clone(self: *const Histogram, rt: *Runtime) ?*Histogram {
        const made = self.create_with_same_layout(rt) orelse return null;
        copy_recorded_data(made.histogram, self.histogram);
        made.prev = self.prev;
        made.exceeds = self.exceeds;
        made.reset_count = self.reset_count;
        made.ewma_alpha = self.ewma_alpha;
        made.ewma_mean = self.ewma_mean;
        made.ewma_variance = self.ewma_variance;
        made.ewma_initialized = self.ewma_initialized;
        made.threshold = self.threshold;
        made.ewma_error_rate = self.ewma_error_rate;
        return made;
    }

    //
    // Histogram::Diff: the values recorded after `other`, an earlier snapshot, was taken.
    //
    pub fn diff(self: *const Histogram, rt: *Runtime, other: *const Histogram, failure: *DiffError) ?*Histogram {
        if (!self.is_compatible(other) or self.histogram.normalizing_index_offset != other.histogram.normalizing_index_offset) {
            failure.* = .incompatible;
            return null;
        }
        const made = self.create_with_same_layout(rt) orelse {
            failure.* = .out_of_memory;
            return null;
        };
        copy_recorded_data(made.histogram, self.histogram);
        made.exceeds = self.exceeds;
        const reset_count = self.reset_count;
        if (reset_count != other.reset_count) {
            made.release(rt);
            failure.* = .reset;
            return null;
        }
        if (made.exceeds < other.exceeds) {
            made.release(rt);
            failure.* = .not_earlier;
            return null;
        }
        const target = made.histogram;
        const source = other.histogram;
        var i: usize = 0;
        while (i < @as(usize, @intCast(target.counts_len))) : (i += 1) {
            if (target.counts[i] < source.counts[i]) {
                made.release(rt);
                failure.* = .not_earlier;
                return null;
            }
            target.counts[i] -= source.counts[i];
        }
        made.exceeds -= other.exceeds;
        hdr.hdr_reset_internal_counters(target);
        failure.* = .none;
        return made;
    }

    //
    // Histogram::IsCompatible: whether both histograms map values to the same indexes.
    //
    pub fn is_compatible(self: *const Histogram, other: *const Histogram) bool {
        return self.histogram.counts_len == other.histogram.counts_len and
            self.histogram.lowest_discernible_value == other.histogram.lowest_discernible_value and
            self.histogram.highest_trackable_value == other.histogram.highest_trackable_value and
            self.histogram.significant_figures == other.histogram.significant_figures;
    }

    //
    // Histogram::GetRecordedSnapshotSource: the cached snapshot when `use_cache` allows and
    // one is cached, an empty snapshot for an empty histogram, or a copy of the counts.
    //
    pub fn get_recorded_snapshot_source(self: *const Histogram, rt: *Runtime, use_cache: bool) RecordedSnapshotSource {
        var source: RecordedSnapshotSource = .{};
        source.generation = self.mutation_generation;
        if (use_cache and self.recorded_snapshot_cache != null) {
            source.snapshot = self.recorded_snapshot_cache.?.retain();
            source.cache_hit = true;
            return source;
        }
        if (self.histogram.total_count == 0) {
            source.snapshot = RecordedSnapshot.create(rt);
            return source;
        }
        var copy: ?*HdrHistogram = null;
        if (hdr.hdr_init(
            self.histogram.lowest_discernible_value,
            self.histogram.highest_trackable_value,
            self.histogram.significant_figures,
            &copy,
        ) != 0) {
            return source;
        }
        source.histogram = copy.?;
        copy_recorded_data(copy.?, self.histogram);
        return source;
    }

    //
    // Histogram::CacheRecordedSnapshot: keeps `snapshot` when nothing changed since
    // `generation`.
    //
    pub fn cache_recorded_snapshot(self: *Histogram, rt: *Runtime, generation: u64, snapshot: *RecordedSnapshot) void {
        if (generation == self.mutation_generation) {
            if (self.recorded_snapshot_cache) |old| old.release(rt);
            self.recorded_snapshot_cache = snapshot.retain();
        }
    }

    //
    // Histogram::UpdateEwma: folds a recorded value into the moving averages.
    //
    pub fn update_ewma(self: *Histogram, value: f64) void {
        if (self.ewma_alpha <= 0) return;
        if (!self.ewma_initialized) {
            self.ewma_mean = value;
            self.ewma_variance = 0;
            self.ewma_initialized = true;
            if (self.threshold > 0) {
                self.ewma_error_rate = if (value > @as(f64, @floatFromInt(self.threshold))) 1.0 else 0.0;
            }
            return;
        }
        const d = value - self.ewma_mean;
        self.ewma_mean = multiply_add(self.ewma_alpha, d, self.ewma_mean);
        self.ewma_variance = (1.0 - self.ewma_alpha) * multiply_add(self.ewma_alpha * d, d, self.ewma_variance);
        if (self.threshold > 0) {
            const exceeded: f64 = if (value > @as(f64, @floatFromInt(self.threshold))) 1.0 else 0.0;
            self.ewma_error_rate = multiply_add(self.ewma_alpha, exceeded - self.ewma_error_rate, self.ewma_error_rate);
        }
    }

    //
    // Histogram::InvalidateRecordedSnapshot.
    //
    pub fn invalidate_recorded_snapshot(self: *Histogram, rt: *Runtime) void {
        self.mutation_generation += 1;
        if (self.recorded_snapshot_cache) |cache| cache.release(rt);
        self.recorded_snapshot_cache = null;
    }

    //
    // Histogram::Reset.
    //
    pub fn reset(self: *Histogram, rt: *Runtime) void {
        hdr.hdr_reset(self.histogram);
        self.invalidate_recorded_snapshot(rt);
        self.reset_count += 1;
        self.exceeds = 0;
        self.prev = 0;
        self.ewma_mean = 0;
        self.ewma_variance = 0;
        self.ewma_error_rate = 0;
        self.ewma_initialized = false;
    }

    //
    // Histogram::Add: adds `other`'s counts and exceeds, returning the values hdr_add dropped.
    //
    pub fn add(self: *Histogram, rt: *Runtime, other: *const Histogram) f64 {
        self.exceeds += other.exceeds;
        if (other.prev > self.prev) self.prev = other.prev;
        const dropped: f64 = @floatFromInt(hdr.hdr_add(self.histogram, other.histogram));
        self.invalidate_recorded_snapshot(rt);
        return dropped;
    }

    //
    // Histogram::Count.
    //
    pub fn count(self: *const Histogram) usize {
        return @bitCast(self.histogram.total_count);
    }

    //
    // Histogram::Min.
    //
    pub fn min(self: *const Histogram) i64 {
        return hdr.hdr_min(self.histogram);
    }

    //
    // Histogram::Max.
    //
    pub fn max(self: *const Histogram) i64 {
        return hdr.hdr_max(self.histogram);
    }

    //
    // Histogram::Mean.
    //
    pub fn mean(self: *const Histogram) f64 {
        return hdr.hdr_mean(self.histogram);
    }

    //
    // Histogram::Stddev.
    //
    pub fn stddev(self: *const Histogram) f64 {
        return hdr.hdr_stddev(self.histogram);
    }

    //
    // Histogram::EwmaMean.
    //
    pub fn ewma_mean_value(self: *const Histogram) f64 {
        return if (self.ewma_initialized) self.ewma_mean else 0;
    }

    //
    // Histogram::EwmaStddev.
    //
    pub fn ewma_stddev_value(self: *const Histogram) f64 {
        return if (self.ewma_initialized) @sqrt(self.ewma_variance) else 0;
    }

    //
    // Histogram::EwmaErrorRate.
    //
    pub fn ewma_error_rate_value(self: *const Histogram) f64 {
        return if (self.ewma_initialized) self.ewma_error_rate else 0;
    }

    //
    // Histogram::Percentile, which CHECKs that the percentile is in (0, 100].
    //
    pub fn percentile(self: *const Histogram, value: f64) i64 {
        assert(value > 0);
        assert(value <= 100);
        return hdr.hdr_value_at_percentile(self.histogram, value);
    }

    //
    // Histogram::CountAt.
    //
    pub fn count_at(self: *const Histogram, value: i64) i64 {
        return hdr.hdr_count_at_value(self.histogram, value);
    }

    //
    // Histogram::RecordCorrected.
    //
    pub fn record_corrected(self: *Histogram, rt: *Runtime, value: i64, expected_interval: i64) bool {
        const recorded = hdr.hdr_record_corrected_value(self.histogram, value, expected_interval);
        if (!recorded) {
            self.exceeds += 1;
        } else {
            self.invalidate_recorded_snapshot(rt);
            self.update_ewma(@floatFromInt(value));
        }
        return recorded;
    }

    //
    // Histogram::Record.
    //
    pub fn record(self: *Histogram, rt: *Runtime, value: i64) bool {
        const recorded = hdr.hdr_record_value(self.histogram, value);
        if (!recorded) {
            self.exceeds += 1;
        } else {
            self.invalidate_recorded_snapshot(rt);
            self.update_ewma(@floatFromInt(value));
        }
        return recorded;
    }

    //
    // Histogram::RecordDelta: records the nanoseconds since the last call, uv_hrtime's clock.
    //
    pub fn record_delta(self: *Histogram, rt: *Runtime) u64 {
        const time = platform_module.monotonic_nanoseconds(&rt.platform);
        var delta: i64 = 0;
        if (self.prev > 0) {
            assert(time >= self.prev);
            delta = @intCast(time - self.prev);
            if (!hdr.hdr_record_value(self.histogram, delta)) {
                self.exceeds += 1;
            } else {
                self.invalidate_recorded_snapshot(rt);
                self.update_ewma(@floatFromInt(delta));
            }
        }
        self.prev = time;
        return @intCast(delta);
    }

    //
    // Histogram::GetMemorySize.
    //
    pub fn get_memory_size(self: *const Histogram) usize {
        return hdr.hdr_get_memory_size(self.histogram);
    }

    //
    // Histogram::Cdf: the share of recorded values at or below `value`.
    //
    pub fn cdf(self: *const Histogram, value: i64) f64 {
        const total = self.histogram.total_count;
        if (total == 0) return 0.0;
        var iter: HdrIter = undefined;
        hdr.hdr_iter_init(&iter, self.histogram);
        while (hdr.hdr_iter_next(&iter)) {
            if (iter.highest_equivalent_value >= value) {
                return @as(f64, @floatFromInt(iter.cumulative_count)) / @as(f64, @floatFromInt(total));
            }
            if (iter.cumulative_count >= total) break;
        }
        return 1.0;
    }

    //
    // Histogram::Skewness.
    //
    pub fn skewness(self: *const Histogram) f64 {
        const total = self.histogram.total_count;
        if (total < 3) return 0.0;
        const m = hdr.hdr_mean(self.histogram);
        var m2: f64 = 0.0;
        var m3: f64 = 0.0;
        var iter: HdrIter = undefined;
        hdr.hdr_iter_recorded_init(&iter, self.histogram);
        while (hdr.hdr_iter_next(&iter)) {
            const dev = @as(f64, @floatFromInt(hdr.hdr_median_equivalent_value(self.histogram, iter.value))) - m;
            const d2 = dev * dev;
            m2 = multiply_add(@floatFromInt(iter.count), d2, m2);
            m3 = multiply_add(@as(f64, @floatFromInt(iter.count)) * d2, dev, m3);
        }
        const n: f64 = @floatFromInt(total);
        const variance = m2 / n;
        if (variance == 0.0) return 0.0;
        const s3 = variance * @sqrt(variance);
        return (m3 / n) / s3;
    }

    //
    // Histogram::Kurtosis: the excess kurtosis.
    //
    pub fn kurtosis(self: *const Histogram) f64 {
        const total = self.histogram.total_count;
        if (total < 4) return 0.0;
        const m = hdr.hdr_mean(self.histogram);
        var m2: f64 = 0.0;
        var m4: f64 = 0.0;
        var iter: HdrIter = undefined;
        hdr.hdr_iter_recorded_init(&iter, self.histogram);
        while (hdr.hdr_iter_next(&iter)) {
            const dev = @as(f64, @floatFromInt(hdr.hdr_median_equivalent_value(self.histogram, iter.value))) - m;
            const d2 = dev * dev;
            m2 = multiply_add(@floatFromInt(iter.count), d2, m2);
            m4 = multiply_add(@as(f64, @floatFromInt(iter.count)) * d2, d2, m4);
        }
        const n: f64 = @floatFromInt(total);
        const variance = m2 / n;
        if (variance == 0.0) return 0.0;
        const s4 = variance * variance;
        return (m4 / n) / s4 - 3.0;
    }

    //
    // Histogram::Subtract: takes `other`'s counts away, stopping each at zero, and returns the
    // values that would have gone below it.
    //
    pub fn subtract(self: *Histogram, rt: *Runtime, other: *const Histogram) f64 {
        var dropped: i64 = 0;
        const len: usize = @intCast(@min(self.histogram.counts_len, other.histogram.counts_len));
        var i: usize = 0;
        while (i < len) : (i += 1) {
            var c = self.histogram.counts[i] - other.histogram.counts[i];
            if (c < 0) {
                dropped += -c;
                c = 0;
            }
            self.histogram.counts[i] = c;
        }
        hdr.hdr_reset_internal_counters(self.histogram);
        self.invalidate_recorded_snapshot(rt);
        self.reset_count += 1;
        self.exceeds = if (self.exceeds > other.exceeds) self.exceeds - other.exceeds else 0;
        return @floatFromInt(dropped);
    }

    //
    // Histogram::KsTest: the Kolmogorov-Smirnov statistic of the two distributions.
    //
    pub fn ks_test(self: *const Histogram, other: *const Histogram) f64 {
        if (self == other) return 0.0;
        const n1 = self.histogram.total_count;
        const n2 = other.histogram.total_count;
        if (n1 == 0 or n2 == 0) return 0.0;
        var max_d: f64 = 0.0;
        var cum1: i64 = 0;
        var cum2: i64 = 0;
        const len = @max(self.histogram.counts_len, other.histogram.counts_len);
        var i: i32 = 0;
        while (i < len) : (i += 1) {
            const index: usize = @intCast(i);
            if (i < self.histogram.counts_len) cum1 += self.histogram.counts[index];
            if (i < other.histogram.counts_len) cum2 += other.histogram.counts[index];
            const cdf1 = @as(f64, @floatFromInt(cum1)) / @as(f64, @floatFromInt(n1));
            const cdf2 = @as(f64, @floatFromInt(cum2)) / @as(f64, @floatFromInt(n2));
            const d = if (cdf1 > cdf2) cdf1 - cdf2 else cdf2 - cdf1;
            if (d > max_d) max_d = d;
        }
        return max_d;
    }

    //
    // Histogram::PercentilesAt.
    //
    pub fn percentiles_at(self: *const Histogram, percentiles: []const f64, values: []i64) void {
        _ = hdr.hdr_value_at_percentiles(self.histogram, percentiles.ptr, values.ptr, percentiles.len);
    }

    //
    // Histogram::MeanCI: the mean and its confidence interval by Student's t-distribution.
    //
    pub fn mean_ci(self: *const Histogram, confidence: f64) MeanCIResult {
        const c = self.histogram.total_count;
        const m = hdr.hdr_mean(self.histogram);
        if (c < 2) {
            const nan = std.math.nan(f64);
            return .{ .mean = m, .lower = nan, .upper = nan };
        }
        const sd = hdr.hdr_stddev(self.histogram);
        if (sd == 0.0) return .{ .mean = m, .lower = m, .upper = m };
        const variance = sd * sd * @as(f64, @floatFromInt(c)) / @as(f64, @floatFromInt(c - 1));
        const standard_error = @sqrt(variance / @as(f64, @floatFromInt(c)));
        const alpha = 1.0 - confidence;
        const t_crit = student_t_upper_quantile(alpha / 2.0, @floatFromInt(c - 1));
        const margin = t_crit * standard_error;
        return .{ .mean = m, .lower = m - margin, .upper = m + margin };
    }

    //
    // Histogram::WelchTest.
    //
    pub fn welch_test(self: *const Histogram, other: *const Histogram, confidence: f64) WelchTestResult {
        const empty: WelchTestResult = .{ .t_statistic = 0, .degrees_of_freedom = 0, .p_value = 1, .ci_lower = 0, .ci_upper = 0 };
        if (self == other) return empty;
        const n1 = self.histogram.total_count;
        const n2 = other.histogram.total_count;
        if (n1 < 2 or n2 < 2) return empty;
        const mean1 = hdr.hdr_mean(self.histogram);
        const mean2 = hdr.hdr_mean(other.histogram);
        const sd1 = hdr.hdr_stddev(self.histogram);
        const sd2 = hdr.hdr_stddev(other.histogram);
        const var1 = sd1 * sd1 * @as(f64, @floatFromInt(n1)) / @as(f64, @floatFromInt(n1 - 1));
        const var2 = sd2 * sd2 * @as(f64, @floatFromInt(n2)) / @as(f64, @floatFromInt(n2 - 1));
        const se1 = var1 / @as(f64, @floatFromInt(n1));
        const se2 = var2 / @as(f64, @floatFromInt(n2));
        const se_sum = se1 + se2;
        if (se_sum == 0.0) return empty;
        const t = (mean1 - mean2) / @sqrt(se_sum);
        const df = (se_sum * se_sum) / multiply_add(se1, se1 / @as(f64, @floatFromInt(n1 - 1)), se2 * se2 / @as(f64, @floatFromInt(n2 - 1)));
        const p = 2.0 * student_t_cdf(-@abs(t), df);
        const alpha = 1.0 - confidence;
        const t_crit = student_t_upper_quantile(alpha / 2.0, df);
        const margin = t_crit * @sqrt(se_sum);
        const d = mean1 - mean2;
        return .{ .t_statistic = t, .degrees_of_freedom = df, .p_value = p, .ci_lower = d - margin, .ci_upper = d + margin };
    }

    //
    // Histogram::MannWhitneyTest: the U statistic, its z-score and the two-tailed p-value.
    //
    pub fn mann_whitney_test(self: *const Histogram, other: *const Histogram) MannWhitneyResult {
        if (self == other) return .{ .u_statistic = 0, .z_score = 0, .p_value = 1 };
        const n1 = self.histogram.total_count;
        const n2 = other.histogram.total_count;
        if (n1 == 0 or n2 == 0) return .{ .u_statistic = 0, .z_score = 0, .p_value = 1 };
        const len = @max(self.histogram.counts_len, other.histogram.counts_len);
        var cum2: i64 = 0;
        var concordant: f64 = 0.0;
        var tied: f64 = 0.0;
        var i: i32 = 0;
        while (i < len) : (i += 1) {
            const c1 = count_or_zero(self.histogram, i);
            const c2 = count_or_zero(other.histogram, i);
            concordant = multiply_add(@floatFromInt(c1), @floatFromInt(cum2), concordant);
            tied = multiply_add(@floatFromInt(c1), @floatFromInt(c2), tied);
            cum2 += c2;
        }
        const u = multiply_add(0.5, tied, concordant);
        const dn1: f64 = @floatFromInt(n1);
        const dn2: f64 = @floatFromInt(n2);
        const mu = dn1 * dn2 / 2.0;
        const n_total = dn1 + dn2;
        var tie_correction: f64 = 0.0;
        i = 0;
        while (i < len) : (i += 1) {
            const c1 = count_or_zero(self.histogram, i);
            const c2 = count_or_zero(other.histogram, i);
            const tk: f64 = @floatFromInt(c1 + c2);
            if (tk > 1) {
                tie_correction += tk * tk * tk - tk;
            }
        }
        const sigma_sq = (dn1 * dn2 / 12.0) * (n_total + 1.0 - tie_correction / (n_total * (n_total - 1.0)));
        if (sigma_sq <= 0.0) return .{ .u_statistic = u, .z_score = 0, .p_value = 1 };
        const z = (u - mu) / @sqrt(sigma_sq);
        const p = 2.0 * normal_cdf(-@abs(z));
        return .{ .u_statistic = u, .z_score = z, .p_value = p };
    }

    //
    // Histogram::CohensD: the effect size by the pooled standard deviation.
    //
    pub fn cohens_d(self: *const Histogram, other: *const Histogram) f64 {
        if (self == other) return 0.0;
        const n1 = self.histogram.total_count;
        const n2 = other.histogram.total_count;
        if (n1 < 2 or n2 < 2) return 0.0;
        const mean1 = hdr.hdr_mean(self.histogram);
        const mean2 = hdr.hdr_mean(other.histogram);
        const sd1 = hdr.hdr_stddev(self.histogram);
        const sd2 = hdr.hdr_stddev(other.histogram);
        const var1 = sd1 * sd1 * @as(f64, @floatFromInt(n1)) / @as(f64, @floatFromInt(n1 - 1));
        const var2 = sd2 * sd2 * @as(f64, @floatFromInt(n2)) / @as(f64, @floatFromInt(n2 - 1));
        const pooled_sd = @sqrt(multiply_add(@floatFromInt(n1 - 1), var1, @as(f64, @floatFromInt(n2 - 1)) * var2) / @as(f64, @floatFromInt(n1 + n2 - 2)));
        if (pooled_sd == 0.0) return 0.0;
        return (mean1 - mean2) / pooled_sd;
    }

    //
    // Histogram::CliffsD: Cliff's delta.
    //
    pub fn cliffs_d(self: *const Histogram, other: *const Histogram) f64 {
        if (self == other) return 0.0;
        const n1 = self.histogram.total_count;
        const n2 = other.histogram.total_count;
        if (n1 == 0 or n2 == 0) return 0.0;
        const len = @max(self.histogram.counts_len, other.histogram.counts_len);
        var cum2: i64 = 0;
        var concordant: f64 = 0.0;
        var tied: f64 = 0.0;
        var i: i32 = 0;
        while (i < len) : (i += 1) {
            const c1 = count_or_zero(self.histogram, i);
            const c2 = count_or_zero(other.histogram, i);
            concordant = multiply_add(@floatFromInt(c1), @floatFromInt(cum2), concordant);
            tied = multiply_add(@floatFromInt(c1), @floatFromInt(c2), tied);
            cum2 += c2;
        }
        const discordant = @as(f64, @floatFromInt(n1)) * @as(f64, @floatFromInt(n2)) - concordant - tied;
        return (concordant - discordant) / (@as(f64, @floatFromInt(n1)) * @as(f64, @floatFromInt(n2)));
    }

    //
    // Histogram::PercentileCI: the value at `pct` and its exact binomial confidence interval.
    //
    pub fn percentile_ci(self: *const Histogram, pct: f64, confidence: f64) PercentileCIResult {
        const value = hdr.hdr_value_at_percentile(self.histogram, pct);
        const n = self.histogram.total_count;
        if (n < 2) {
            return .{ .value = value, .lower = value, .upper = value };
        }
        const p = pct / 100.0;
        const alpha = 1.0 - confidence;
        var lo: i64 = 0;
        var hi: i64 = n;
        while (lo < hi) {
            const mid = lo + @divTrunc(hi - lo + 1, 2);
            if (binomial_cdf(mid - 1, n, p) <= alpha / 2.0) {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        const lower_pct = @as(f64, @floatFromInt(lo)) / @as(f64, @floatFromInt(n)) * 100.0;
        lo = 0;
        hi = n;
        while (lo < hi) {
            const mid = lo + @divTrunc(hi - lo, 2);
            if (binomial_cdf(mid - 1, n, p) >= 1.0 - alpha / 2.0) {
                hi = mid;
            } else {
                lo = mid + 1;
            }
        }
        const upper_pct = @as(f64, @floatFromInt(lo)) / @as(f64, @floatFromInt(n)) * 100.0;
        const lower_val = hdr.hdr_value_at_percentile(self.histogram, lower_pct);
        const upper_val = hdr.hdr_value_at_percentile(self.histogram, upper_pct);
        return .{ .value = value, .lower = lower_val, .upper = upper_val };
    }

    //
    // Histogram::Export: the histogram as node's CBOR map, which Import reads back.
    //
    pub fn export_bytes(self: *const Histogram, rt: *Runtime, out: *std.ArrayList(u8)) void {
        const h = self.histogram;
        var non_zero: i32 = 0;
        var i: usize = 0;
        while (i < @as(usize, @intCast(h.counts_len))) : (i += 1) {
            if (h.counts[i] != 0) non_zero += 1;
        }
        const has_ewma = self.ewma_alpha > 0;
        const map_size: u64 = if (has_ewma) 12 else 11;
        cbor_write_uint(rt, out, cbor_map, map_size);
        cbor_write_uint(rt, out, cbor_uint, key_version);
        cbor_write_uint(rt, out, cbor_uint, export_version);
        cbor_write_uint(rt, out, cbor_uint, key_lowest);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(h.lowest_discernible_value));
        cbor_write_uint(rt, out, cbor_uint, key_highest);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(h.highest_trackable_value));
        cbor_write_uint(rt, out, cbor_uint, key_figures);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(@as(i64, h.significant_figures)));
        cbor_write_uint(rt, out, cbor_uint, key_total_count);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(h.total_count));
        cbor_write_uint(rt, out, cbor_uint, key_min);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(h.min_value));
        cbor_write_uint(rt, out, cbor_uint, key_max);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(h.max_value));
        cbor_write_uint(rt, out, cbor_uint, key_norm_offset);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(@as(i64, h.normalizing_index_offset)));
        cbor_write_uint(rt, out, cbor_uint, key_conv_ratio);
        cbor_write_float64(rt, out, h.conversion_ratio);
        cbor_write_uint(rt, out, cbor_uint, key_counts_len);
        cbor_write_uint(rt, out, cbor_uint, @bitCast(@as(i64, h.counts_len)));
        cbor_write_uint(rt, out, cbor_uint, key_counts);
        cbor_write_uint(rt, out, cbor_array, @as(u64, @intCast(non_zero)) * 2);
        var prev_idx: i32 = 0;
        var index: i32 = 0;
        while (index < h.counts_len) : (index += 1) {
            const c = h.counts[@intCast(index)];
            if (c != 0) {
                cbor_write_uint(rt, out, cbor_uint, @bitCast(@as(i64, index - prev_idx)));
                cbor_write_uint(rt, out, cbor_uint, @bitCast(c));
                prev_idx = index;
            }
        }
        if (has_ewma) {
            cbor_write_uint(rt, out, cbor_uint, key_ewma);
            cbor_write_uint(rt, out, cbor_map, 5);
            cbor_write_uint(rt, out, cbor_uint, ewma_key_alpha);
            cbor_write_float64(rt, out, self.ewma_alpha);
            cbor_write_uint(rt, out, cbor_uint, ewma_key_mean);
            cbor_write_float64(rt, out, self.ewma_mean);
            cbor_write_uint(rt, out, cbor_uint, ewma_key_variance);
            cbor_write_float64(rt, out, self.ewma_variance);
            cbor_write_uint(rt, out, cbor_uint, ewma_key_error_rate);
            cbor_write_float64(rt, out, self.ewma_error_rate);
            cbor_write_uint(rt, out, cbor_uint, ewma_key_threshold);
            cbor_write_uint(rt, out, cbor_uint, @bitCast(self.threshold));
        }
    }

    //
    // Histogram::Import: a histogram from node's CBOR export, or null when the data is not one.
    //
    pub fn import(rt: *Runtime, data: []const u8) ?*Histogram {
        var p: usize = 0;
        const end = data;
        var map_size: u64 = 0;
        if (!cbor_read_argument(end, &p, cbor_map, &map_size)) return null;
        var lowest: i64 = 1;
        var highest: i64 = std.math.maxInt(i64);
        var figures: i32 = 3;
        var total_count: i64 = 0;
        var min_value: i64 = std.math.maxInt(i64);
        var max_value: i64 = 0;
        var norm_offset: i32 = 0;
        var conv_ratio: f64 = 1.0;
        var counts_len: i32 = 0;
        var version: u64 = strict_export_version;
        var seen_keys: u64 = 0;
        var seen_ewma_keys: u64 = 0;
        var has_unknown_keys = false;
        const gpa = runtime_state.system_allocator(rt);
        var sparse_counts: std.ArrayList(SparseCount) = .empty;
        defer sparse_counts.deinit(gpa);
        var ewma_alpha: f64 = 0;
        var ewma_mean: f64 = 0;
        var ewma_variance: f64 = 0;
        var ewma_error_rate: f64 = 0;
        var threshold: i64 = 0;
        var i: u64 = 0;
        while (i < map_size) : (i += 1) {
            var key: u64 = 0;
            if (!cbor_read_argument(end, &p, cbor_uint, &key)) return null;
            if (key > key_ewma) {
                if (!cbor_skip_item(end, &p, 0)) return null;
                has_unknown_keys = true;
                continue;
            }
            if (!mark_seen(&seen_keys, key)) return null;
            switch (key) {
                key_version => {
                    if (!cbor_read_argument(end, &p, cbor_uint, &version)) return null;
                    if (version < strict_export_version or version > export_version) return null;
                },
                key_lowest => if (!cbor_read_int64(end, &p, &lowest)) return null,
                key_highest => if (!cbor_read_int64(end, &p, &highest)) return null,
                key_figures => if (!cbor_read_int32(end, &p, &figures)) return null,
                key_total_count => if (!cbor_read_int64(end, &p, &total_count)) return null,
                key_min => if (!cbor_read_int64(end, &p, &min_value)) return null,
                key_max => if (!cbor_read_int64(end, &p, &max_value)) return null,
                key_norm_offset => if (!cbor_read_int32(end, &p, &norm_offset)) return null,
                key_conv_ratio => if (!cbor_read_number(end, &p, &conv_ratio)) return null,
                key_counts_len => if (!cbor_read_int32(end, &p, &counts_len)) return null,
                key_counts => {
                    var arr_len: u64 = 0;
                    if (!cbor_read_argument(end, &p, cbor_array, &arr_len)) return null;
                    if (arr_len % 2 != 0) return null;
                    if (arr_len > end.len - p) return null;
                    sparse_counts.ensureTotalCapacity(gpa, @intCast(arr_len / 2)) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                    var acc_idx: i64 = 0;
                    var j: u64 = 0;
                    while (j < arr_len) : (j += 2) {
                        var delta: i32 = 0;
                        var cnt: i64 = 0;
                        if (!cbor_read_int32(end, &p, &delta)) return null;
                        if (!cbor_read_int64(end, &p, &cnt)) return null;
                        if (j > 0 and delta == 0) return null;
                        acc_idx += delta;
                        if (acc_idx > std.math.maxInt(i32)) return null;
                        sparse_counts.appendAssumeCapacity(.{ .index = @intCast(acc_idx), .count = cnt });
                    }
                },
                key_ewma => {
                    var sub_size: u64 = 0;
                    if (!cbor_read_argument(end, &p, cbor_map, &sub_size)) return null;
                    var j: u64 = 0;
                    while (j < sub_size) : (j += 1) {
                        var sub_key: u64 = 0;
                        if (!cbor_read_argument(end, &p, cbor_uint, &sub_key)) return null;
                        if (sub_key > ewma_key_threshold) {
                            if (!cbor_skip_item(end, &p, 0)) return null;
                            has_unknown_keys = true;
                            continue;
                        }
                        if (!mark_seen(&seen_ewma_keys, sub_key)) return null;
                        switch (sub_key) {
                            ewma_key_alpha => if (!cbor_read_number(end, &p, &ewma_alpha)) return null,
                            ewma_key_mean => if (!cbor_read_number(end, &p, &ewma_mean)) return null,
                            ewma_key_variance => if (!cbor_read_number(end, &p, &ewma_variance)) return null,
                            ewma_key_error_rate => if (!cbor_read_number(end, &p, &ewma_error_rate)) return null,
                            else => if (!cbor_read_int64(end, &p, &threshold)) return null,
                        }
                    }
                },
                else => unreachable,
            }
        }
        if (version == strict_export_version and has_unknown_keys) return null;
        var opts: Options = .{ .lowest = lowest, .highest = highest, .figures = figures };
        if (ewma_alpha > 0 and ewma_alpha < 1) {
            opts.half_life = -1.0 / std.math.log2(1.0 - ewma_alpha);
        }
        opts.threshold = threshold;
        const made = create(rt, opts) orelse return null;
        if (made.histogram.counts_len != counts_len or norm_offset < 0 or norm_offset >= counts_len) {
            made.release(rt);
            return null;
        }
        var observed_total_count: i64 = 0;
        for (sparse_counts.items) |entry| {
            if (entry.index < 0 or entry.index >= counts_len or entry.count > std.math.maxInt(i64) - observed_total_count) {
                made.release(rt);
                return null;
            }
            observed_total_count += entry.count;
            made.histogram.counts[@intCast(entry.index)] = entry.count;
        }
        made.histogram.normalizing_index_offset = norm_offset;
        made.histogram.conversion_ratio = conv_ratio;
        hdr.hdr_reset_internal_counters(made.histogram);
        if (has_key(seen_keys, key_total_count) and total_count != made.histogram.total_count) {
            made.release(rt);
            return null;
        }
        if (has_key(seen_keys, key_min)) made.histogram.min_value = min_value;
        if (has_key(seen_keys, key_max)) made.histogram.max_value = max_value;
        if (ewma_alpha > 0) {
            made.ewma_mean = ewma_mean;
            made.ewma_variance = ewma_variance;
            made.ewma_error_rate = ewma_error_rate;
            made.ewma_initialized = true;
        }
        return made;
    }
};

//
// One (index, count) pair of an import's sparse counts.
//
const SparseCount = struct {
    //
    // The absolute index.
    //
    index: i32,
    //
    // The count at it.
    //
    count: i64,
};

//
// The count at `index` of `h`, or 0 past its end, as the tests over two histograms read it.
//
fn count_or_zero(h: *const HdrHistogram, index: i32) i64 {
    return if (index < h.counts_len) h.counts[@intCast(index)] else 0;
}

//
// CopyRecordedData: copies `source`'s recorded data into `target`, made with the same layout.
//
pub fn copy_recorded_data(target: *HdrHistogram, source: *const HdrHistogram) void {
    assert(target.counts_len == source.counts_len);
    target.min_value = source.min_value;
    target.max_value = source.max_value;
    target.normalizing_index_offset = source.normalizing_index_offset;
    target.conversion_ratio = source.conversion_ratio;
    target.total_count = source.total_count;
    const len: usize = @intCast(source.counts_len);
    @memcpy(target.counts[0..len], source.counts[0..len]);
}

//
// Histogram::BuildRecordedSnapshot: the recorded buckets of `histogram`.
//
pub fn build_recorded_snapshot(rt: *Runtime, histogram: *const HdrHistogram) *RecordedSnapshot {
    const snapshot = RecordedSnapshot.create(rt);
    snapshot.total_count = histogram.total_count;
    if (snapshot.total_count == 0) return snapshot;
    var occupied: usize = 0;
    var i: usize = 0;
    while (i < @as(usize, @intCast(histogram.counts_len))) : (i += 1) {
        if (histogram.counts[i] != 0) occupied += 1;
    }
    const gpa = runtime_state.system_allocator(rt);
    snapshot.buckets.ensureTotalCapacity(gpa, occupied) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    var iter: HdrIter = undefined;
    hdr.hdr_iter_recorded_init(&iter, histogram);
    while (hdr.hdr_iter_next(&iter)) {
        snapshot.buckets.append(gpa, .{
            .value = @floatFromInt(iter.median_equivalent_value),
            .resolution = @floatFromInt(hdr.hdr_size_of_equivalent_value_range(histogram, iter.value)),
            .count = iter.count,
            .cumulative_count = iter.cumulative_count,
        }) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    return snapshot;
}

//
// Whether node's build runs here rounds a multiply and the add after it once: node's aarch64
// builds, GCC's for Linux and clang's for macOS, compile its C++ with floating-point
// contraction, which turns each a * b + c into one fused multiply-add, so the last digits differ
// from the x86_64 builds, which round twice. The runtime image is the same for every operating
// system, so note_platform sets it when the module is made.
//
pub var fuses_multiply_add: bool = false;

//
// Notes whether this platform's node fuses a multiply and an add, for multiply_add.
//
pub fn note_platform(rt: *Runtime) void {
    fuses_multiply_add = builtin.cpu.arch == .aarch64 and rt.platform.os != .windows;
}

//
// a * b + c as node's compiled C++ works it out on this platform.
//
pub fn multiply_add(a: f64, b: f64, c: f64) f64 {
    if (fuses_multiply_add) {
        return @mulAdd(f64, a, b, c);
    }
    return a * b + c;
}

// ------------------------------------------------------------------------------------------
// The distributions (histogram.cc's anonymous namespace)
// ------------------------------------------------------------------------------------------

//
// BetaContinuedFraction: the continued fraction of the regularized incomplete beta function by
// Lentz's modified method, Numerical Recipes in C, 2nd edition, section 6.4.
//
pub fn beta_continued_fraction(a: f64, b: f64, x: f64) f64 {
    const fpmin = 1e-30;
    const maxit = 200;
    const eps = 3e-12;
    const qab = a + b;
    const qap = a + 1.0;
    const qam = a - 1.0;
    var c: f64 = 1.0;
    var d = 1.0 - qab * x / qap;
    if (@abs(d) < fpmin) d = fpmin;
    d = 1.0 / d;
    var h = d;
    var m: i32 = 1;
    while (m <= maxit) : (m += 1) {
        const mf: f64 = @floatFromInt(m);
        const m2f: f64 = @floatFromInt(2 * m);
        var aa = mf * (b - mf) * x / ((qam + m2f) * (a + m2f));
        d = multiply_add(aa, d, 1.0);
        if (@abs(d) < fpmin) d = fpmin;
        c = 1.0 + aa / c;
        if (@abs(c) < fpmin) c = fpmin;
        d = 1.0 / d;
        h *= d * c;
        aa = -(a + mf) * (qab + mf) * x / ((a + m2f) * (qap + m2f));
        d = multiply_add(aa, d, 1.0);
        if (@abs(d) < fpmin) d = fpmin;
        c = 1.0 + aa / c;
        if (@abs(c) < fpmin) c = fpmin;
        d = 1.0 / d;
        const del = d * c;
        h *= del;
        if (@abs(del - 1.0) <= eps) break;
    }
    return h;
}

//
// BetaParameters: a beta distribution's shapes and the values its CDF reuses.
//
pub const BetaParameters = struct {
    a: f64,
    b: f64,
    log_normalization: f64,
    mean: f64,
    standard_deviation: f64,
    skewness: f64,
    excess_kurtosis: f64,
    log_scale: f64,
    symmetry_point: f64,
    use_asymptotic_front: bool,
    use_asymptotic_cdf: bool,
};

//
// StirlingCorrection: the series that corrects Stirling's approximation of log gamma.
//
pub fn stirling_correction(x: f64) f64 {
    const inverse = 1.0 / x;
    const inverse_squared = inverse * inverse;
    return inverse * (1.0 / 12.0 + inverse_squared * (-1.0 / 360.0 + inverse_squared * (1.0 / 1260.0 + inverse_squared * (-1.0 / 1680.0 + inverse_squared / 1188.0))));
}

//
// MakeBetaParameters.
//
pub fn make_beta_parameters(a: f64, b: f64, approximate_large_shapes: bool) BetaParameters {
    const sum = a + b;
    const m = a / sum;
    const use_asymptotic_front = approximate_large_shapes and a >= 8.0 and b >= 8.0;
    const use_asymptotic_cdf = approximate_large_shapes and a * b / sum >= 25000.0;
    const variance = m * (1.0 - m) / (sum + 1.0);
    const skew = 2.0 * (b - a) * @sqrt(sum + 1.0) / ((sum + 2.0) * @sqrt(a * b));
    const excess_kurtosis = 6.0 * ((a - b) * (a - b) * (sum + 1.0) - a * b * (sum + 2.0)) / (a * b * (sum + 2.0) * (sum + 3.0));
    return .{
        .a = a,
        .b = b,
        .log_normalization = if (use_asymptotic_front) 0.0 else c_lgamma(sum) - c_lgamma(a) - c_lgamma(b),
        .mean = m,
        .standard_deviation = @sqrt(variance),
        .skewness = skew,
        .excess_kurtosis = excess_kurtosis,
        .log_scale = if (use_asymptotic_front)
            0.5 * @log(sum * m * (1.0 - m) / (2.0 * std.math.pi)) + stirling_correction(sum) - stirling_correction(a) - stirling_correction(b)
        else
            0.0,
        .symmetry_point = (a + 1.0) / (sum + 2.0),
        .use_asymptotic_front = use_asymptotic_front,
        .use_asymptotic_cdf = use_asymptotic_cdf,
    };
}

//
// ReflectBetaParameters: the parameters of the reflected distribution, Beta(b, a).
//
pub fn reflect_beta_parameters(params: BetaParameters) BetaParameters {
    return .{
        .a = params.b,
        .b = params.a,
        .log_normalization = params.log_normalization,
        .mean = 1.0 - params.mean,
        .standard_deviation = params.standard_deviation,
        .skewness = -params.skewness,
        .excess_kurtosis = params.excess_kurtosis,
        .log_scale = params.log_scale,
        .symmetry_point = 1.0 - params.symmetry_point,
        .use_asymptotic_front = params.use_asymptotic_front,
        .use_asymptotic_cdf = params.use_asymptotic_cdf,
    };
}

//
// BetaFront: x^a (1 - x)^b / B(a, b).
//
pub fn beta_front(params: BetaParameters, x: f64) f64 {
    if (x <= 0.0 or x >= 1.0) return 0.0;
    var log_front: f64 = undefined;
    if (params.use_asymptotic_front) {
        log_front = params.a * std.math.log1p((x - params.mean) / params.mean) + params.b * std.math.log1p((params.mean - x) / (1.0 - params.mean)) + params.log_scale;
    } else {
        log_front = params.log_normalization + params.a * @log(x) + params.b * @log(1.0 - x);
    }
    return c_exp(log_front);
}

//
// AsymptoticBetaCdf: the Edgeworth expansion of the beta CDF for large shapes.
//
pub fn asymptotic_beta_cdf(params: BetaParameters, x: f64, front_out: ?*f64) f64 {
    const z = (x - params.mean) / params.standard_deviation;
    const normal = 0.5 * c_erfc(-z / std.math.sqrt2);
    if (@abs(z) >= 8.0) {
        if (front_out) |front| front.* = 0.0;
        return normal;
    }
    const z2 = z * z;
    const z3 = z2 * z;
    const normal_pdf = c_exp(-0.5 * z2) / @sqrt(2.0 * std.math.pi);
    if (front_out) |front| {
        const z4 = z2 * z2;
        const z6 = z3 * z3;
        const density_correction = 1.0 + params.skewness / 6.0 * (z3 - 3.0 * z) + params.excess_kurtosis / 24.0 * (z4 - 6.0 * z2 + 3.0) + params.skewness * params.skewness / 72.0 * (z6 - 15.0 * z4 + 45.0 * z2 - 15.0);
        front.* = x * (1.0 - x) * normal_pdf / params.standard_deviation * @max(0.0, density_correction);
    }
    const correction = params.skewness / 6.0 * (1.0 - z2) - params.excess_kurtosis / 24.0 * (z3 - 3.0 * z) - params.skewness * params.skewness / 72.0 * (z3 * z2 - 10.0 * z3 + 15.0 * z);
    return std.math.clamp(normal + normal_pdf * correction, 0.0, 1.0);
}

//
// RegularizedIncompleteBeta: I_x(a, b), with the front x^a (1 - x)^b / B(a, b) given back in
// `front_out` when it is asked for.
//
pub fn regularized_incomplete_beta_with(params: BetaParameters, x: f64, front_out: ?*f64) f64 {
    if (front_out) |front| front.* = 0.0;
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    if (params.use_asymptotic_cdf) {
        return asymptotic_beta_cdf(params, x, front_out);
    }
    const front = beta_front(params, x);
    if (front_out) |out| out.* = front;
    if (x < params.symmetry_point) {
        return front * beta_continued_fraction(params.a, params.b, x) / params.a;
    }
    return 1.0 - front * beta_continued_fraction(params.b, params.a, 1.0 - x) / params.b;
}

//
// RegularizedIncompleteBeta(a, b, x).
//
pub fn regularized_incomplete_beta(a: f64, b: f64, x: f64) f64 {
    return regularized_incomplete_beta_with(make_beta_parameters(a, b, false), x, null);
}

//
// NormalCdf: P(Z <= x) for the standard normal distribution.
//
pub fn normal_cdf(x: f64) f64 {
    return 0.5 * c_erfc(-x * std.math.sqrt2 / 2.0);
}

//
// StudentTCdf: P(T <= t) for `df` degrees of freedom.
//
pub fn student_t_cdf(t: f64, df: f64) f64 {
    const squared = t * t;
    const denominator = df + squared;
    if (squared < df) {
        const x = squared / denominator;
        const ibeta = regularized_incomplete_beta(0.5, df / 2.0, x);
        return if (t >= 0.0) multiply_add(0.5, ibeta, 0.5) else 0.5 - 0.5 * ibeta;
    }
    const x = df / denominator;
    const ibeta = regularized_incomplete_beta(df / 2.0, 0.5, x);
    return if (t >= 0.0) 1.0 - 0.5 * ibeta else 0.5 * ibeta;
}

//
// StudentTUpperQuantile: the positive t whose upper tail holds `p`, by bisection.
//
pub fn student_t_upper_quantile(p: f64, df: f64) f64 {
    var lo: f64 = 0.0;
    var hi: f64 = 1.0;
    while (student_t_cdf(-hi, df) > p) hi *= 2.0;
    var i: i32 = 0;
    while (i < 100) : (i += 1) {
        const mid = (lo + hi) / 2.0;
        if (student_t_cdf(-mid, df) > p) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    return (lo + hi) / 2.0;
}

//
// BinomialCdf: P(X <= k) for X ~ Binomial(n, p), by I_{1-p}(n - k, k + 1).
//
pub fn binomial_cdf(k: i64, n: i64, p: f64) f64 {
    if (k < 0) return 0.0;
    if (k >= n) return 1.0;
    return regularized_incomplete_beta(@floatFromInt(n - k), @floatFromInt(k + 1), 1.0 - p);
}

//
// QrdeDequantization: how a QRDE spreads values within their buckets.
//
pub const QrdeDequantization = enum(u32) { none, hdr, all };

//
// QrdeResult: the quantiles and densities of a QRDE.
//
pub const QrdeResult = struct {
    //
    // The quantile at each probability.
    //
    quantiles: std.ArrayList(f64) = .empty,
    //
    // The density between each pair of quantiles.
    //
    densities: std.ArrayList(f64) = .empty,
    //
    // How often a quantile was raised to the one before it.
    //
    corrections: usize = 0,

    //
    // Frees the lists.
    //
    pub fn deinit(self: *QrdeResult, rt: *Runtime) void {
        const gpa = runtime_state.system_allocator(rt);
        self.quantiles.deinit(gpa);
        self.densities.deinit(gpa);
    }
};

//
// QrdeShouldDequantize.
//
pub fn qrde_should_dequantize(bucket: RecordedBucket, dequantization: QrdeDequantization) bool {
    return bucket.count > 1 and (dequantization == .all or (dequantization == .hdr and bucket.resolution > 1.0));
}

//
// The (lower, upper) range QrdeBucketRange gives.
//
pub const Range = struct { first: f64, second: f64 };

//
// QrdeBucketRange: the range the values of bucket `index` spread over.
//
pub fn qrde_bucket_range(snapshot: *const RecordedSnapshot, index: usize, dequantization: QrdeDequantization) Range {
    const bucket = snapshot.buckets.items[index];
    if (!qrde_should_dequantize(bucket, dequantization)) {
        return .{ .first = bucket.value, .second = bucket.value };
    }
    const half_resolution = bucket.resolution / 2.0;
    if (snapshot.buckets.items.len == 1) {
        return .{ .first = bucket.value - half_resolution, .second = bucket.value + half_resolution };
    }
    if (index == 0) {
        return .{ .first = bucket.value, .second = bucket.value + half_resolution };
    }
    if (index + 1 == snapshot.buckets.items.len) {
        return .{ .first = bucket.value - half_resolution, .second = bucket.value };
    }
    return .{ .first = bucket.value - half_resolution, .second = bucket.value + half_resolution };
}

//
// QrdeExactSupport: narrows the buckets whose weight is not negligible.
//
pub fn qrde_exact_support(snapshot: *const RecordedSnapshot, params: BetaParameters, reflected: BetaParameters, total: f64, begin_index: *usize, end_index: *usize) bool {
    const tail_mass = 0x1p-80;
    const buckets = snapshot.buckets.items;
    var lo: usize = 0;
    var hi: usize = buckets.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const rank = @as(f64, @floatFromInt(buckets[mid].cumulative_count)) / total;
        const cdf_value = regularized_incomplete_beta_with(params, rank, null);
        if (!std.math.isFinite(cdf_value)) return false;
        if (cdf_value < tail_mass) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if (lo == buckets.len) return false;
    const first = lo;
    lo = first;
    hi = buckets.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const remaining_rank = @as(f64, @floatFromInt(snapshot.total_count - buckets[mid].cumulative_count)) / total;
        const survival = regularized_incomplete_beta_with(reflected, remaining_rank, null);
        if (!std.math.isFinite(survival)) return false;
        if (survival > tail_mass) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if (lo == buckets.len or lo < first) return false;
    begin_index.* = first;
    end_index.* = lo + 1;
    return true;
}

//
// std::lower_bound over the buckets by cumulative count, from `start`.
//
fn lower_bound_cumulative(buckets: []const RecordedBucket, start: usize, cumulative: f64) usize {
    var first = start;
    var len = buckets.len - start;
    while (len > 0) {
        const half = len / 2;
        const middle = first + half;
        if (@as(f64, @floatFromInt(buckets[middle].cumulative_count)) < cumulative) {
            first = middle + 1;
            len = len - half - 1;
        } else {
            len = half;
        }
    }
    return first;
}

//
// QrdeQuantile: the Harrell-Davis quantile at `p`.
//
pub fn qrde_quantile(snapshot: *const RecordedSnapshot, p: f64, dequantization: QrdeDequantization) f64 {
    const buckets = snapshot.buckets.items;
    const total: f64 = @floatFromInt(snapshot.total_count);
    const a = (total + 1.0) * p;
    const b = (total + 1.0) * (1.0 - p);
    const mass_params = make_beta_parameters(a, b, true);
    const reflected_params = reflect_beta_parameters(mass_params);
    var begin_index: usize = 0;
    var end_index: usize = buckets.len;
    if (mass_params.use_asymptotic_cdf) {
        const support_deviations = 12.0;
        const lower_rank = @max(0.0, mass_params.mean - support_deviations * mass_params.standard_deviation);
        const upper_rank = @min(1.0, mass_params.mean + support_deviations * mass_params.standard_deviation);
        const first = lower_bound_cumulative(buckets, 0, lower_rank * total);
        const last = lower_bound_cumulative(buckets, first, upper_rank * total);
        begin_index = first;
        if (last != buckets.len) {
            end_index = last + 1;
        }
    } else if (buckets.len >= 512) {
        _ = qrde_exact_support(snapshot, mass_params, reflected_params, total, &begin_index, &end_index);
    }
    const dequantize = dequantization != .none;
    const first_range = qrde_bucket_range(snapshot, 0, dequantization);
    const last_range = qrde_bucket_range(snapshot, buckets.len - 1, dequantization);
    const lower_endpoint = first_range.first;
    const upper_endpoint = last_range.second;
    var previous_cdf: f64 = 0.0;
    var previous_survival: f64 = 0.0;
    var previous_front: f64 = 0.0;
    var previous_count: i64 = if (begin_index == 0) 0 else buckets[begin_index - 1].cumulative_count;
    if (previous_count != 0) {
        const previous_rank = @as(f64, @floatFromInt(previous_count)) / total;
        previous_cdf = regularized_incomplete_beta_with(mass_params, previous_rank, if (dequantize) &previous_front else null);
        if (!std.math.isFinite(previous_cdf) or (dequantize and !std.math.isFinite(previous_front))) {
            begin_index = 0;
            end_index = buckets.len;
            previous_count = 0;
            previous_cdf = 0.0;
            previous_front = 0.0;
        } else {
            previous_cdf = std.math.clamp(previous_cdf, 0.0, 1.0);
        }
    }
    var quantile = lower_endpoint * previous_cdf;
    var using_survival = false;
    var i = begin_index;
    while (i < end_index) : (i += 1) {
        const bucket = buckets[i];
        const u_0 = @as(f64, @floatFromInt(previous_count)) / total;
        const u_1 = @as(f64, @floatFromInt(bucket.cumulative_count)) / total;
        var front: f64 = 0.0;
        var mass: f64 = undefined;
        if (u_1 <= mass_params.symmetry_point) {
            const cdf_value = std.math.clamp(regularized_incomplete_beta_with(mass_params, u_1, if (dequantize) &front else null), previous_cdf, 1.0);
            mass = cdf_value - previous_cdf;
            previous_cdf = cdf_value;
        } else {
            const remaining_rank = @as(f64, @floatFromInt(snapshot.total_count - bucket.cumulative_count)) / total;
            var survival = regularized_incomplete_beta_with(reflected_params, remaining_rank, if (dequantize) &front else null);
            if (using_survival) {
                survival = std.math.clamp(survival, 0.0, previous_survival);
                mass = previous_survival - survival;
            } else {
                survival = std.math.clamp(survival, 0.0, 1.0 - previous_cdf);
                mass = 1.0 - previous_cdf - survival;
                using_survival = true;
            }
            previous_survival = survival;
        }
        if (!qrde_should_dequantize(bucket, dequantization)) {
            quantile = multiply_add(bucket.value, mass, quantile);
        } else {
            const sum = a + b;
            const rank_width = @as(f64, @floatFromInt(bucket.count)) / total;
            const local_moment = std.math.clamp((a / sum - u_0) * mass - (front - previous_front) / sum, 0.0, rank_width * mass);
            const range = qrde_bucket_range(snapshot, i, dequantization);
            quantile += multiply_add(range.first, mass, (range.second - range.first) * local_moment / rank_width);
        }
        previous_front = front;
        previous_count = bucket.cumulative_count;
    }
    const remaining_mass = if (using_survival) previous_survival else 1.0 - previous_cdf;
    quantile = multiply_add(upper_endpoint, std.math.clamp(remaining_mass, 0.0, 1.0), quantile);
    return quantile;
}

//
// CalculateQrde.
//
pub fn calculate_qrde(rt: *Runtime, snapshot: *const RecordedSnapshot, probabilities: []const f64, dequantization: QrdeDequantization) QrdeResult {
    var result: QrdeResult = .{};
    if (snapshot.buckets.items.len == 0) return result;
    const gpa = runtime_state.system_allocator(rt);
    result.quantiles.resize(gpa, probabilities.len) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    @memset(result.quantiles.items, 0);
    result.densities.resize(gpa, probabilities.len - 1) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    @memset(result.densities.items, 0);
    const first_range = qrde_bucket_range(snapshot, 0, dequantization);
    const last_range = qrde_bucket_range(snapshot, snapshot.buckets.items.len - 1, dequantization);
    const quantiles = result.quantiles.items;
    quantiles[0] = first_range.first;
    quantiles[quantiles.len - 1] = last_range.second;
    var i: usize = 1;
    while (i + 1 < probabilities.len) : (i += 1) {
        var value = qrde_quantile(snapshot, probabilities[i], dequantization);
        value = std.math.clamp(value, quantiles[0], quantiles[quantiles.len - 1]);
        if (value < quantiles[i - 1]) {
            value = quantiles[i - 1];
            result.corrections += 1;
        }
        quantiles[i] = value;
    }
    for (result.densities.items, 0..) |*density, index| {
        const width = quantiles[index + 1] - quantiles[index];
        const probability_mass = probabilities[index + 1] - probabilities[index];
        density.* = if (width == 0.0) std.math.inf(f64) else probability_mass / width;
    }
    return result;
}

//
// QrdeDequantizationName.
//
pub fn qrde_dequantization_name(dequantization: QrdeDequantization) []const u8 {
    return switch (dequantization) {
        .none => "none",
        .hdr => "hdr",
        .all => "all",
    };
}

// ------------------------------------------------------------------------------------------
// The CBOR encoder and decoder of histogram.cc (RFC 8949)
// ------------------------------------------------------------------------------------------

// The CBOR major types and the float64 initial byte.
const cbor_uint: u8 = 0 << 5;
const cbor_array: u8 = 4 << 5;
const cbor_map: u8 = 5 << 5;
const cbor_float64: u8 = 0xfb;

// The export format versions: 2 is written, 1 and 2 are read.
const export_version: u64 = 2;
const strict_export_version: u64 = 1;

// The keys of the top-level map.
const key_version: u64 = 0;
const key_lowest: u64 = 1;
const key_highest: u64 = 2;
const key_figures: u64 = 3;
const key_total_count: u64 = 4;
const key_min: u64 = 5;
const key_max: u64 = 6;
const key_norm_offset: u64 = 7;
const key_conv_ratio: u64 = 8;
const key_counts_len: u64 = 9;
const key_counts: u64 = 10;
const key_ewma: u64 = 11;

// The keys of the EWMA map.
const ewma_key_alpha: u64 = 0;
const ewma_key_mean: u64 = 1;
const ewma_key_variance: u64 = 2;
const ewma_key_error_rate: u64 = 3;
const ewma_key_threshold: u64 = 4;

//
// The nesting depth CborSkipItem goes to.
//
const cbor_max_skip_depth: i32 = 16;

//
// Appends `byte` to `out`.
//
fn push(rt: *Runtime, out: *std.ArrayList(u8), byte: u8) void {
    out.append(runtime_state.system_allocator(rt), byte) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// CborWriteUint: a data item of major type `major` with argument `val`.
//
pub fn cbor_write_uint(rt: *Runtime, out: *std.ArrayList(u8), major: u8, val: u64) void {
    if (val <= 23) {
        push(rt, out, major | @as(u8, @intCast(val)));
    } else if (val <= 0xff) {
        push(rt, out, major | 24);
        push(rt, out, @truncate(val));
    } else if (val <= 0xffff) {
        push(rt, out, major | 25);
        push(rt, out, @truncate(val >> 8));
        push(rt, out, @truncate(val));
    } else if (val <= 0xffffffff) {
        push(rt, out, major | 26);
        var shift: u6 = 24;
        while (true) : (shift -= 8) {
            push(rt, out, @truncate(val >> shift));
            if (shift == 0) break;
        }
    } else {
        push(rt, out, major | 27);
        var shift: u6 = 56;
        while (true) : (shift -= 8) {
            push(rt, out, @truncate(val >> shift));
            if (shift == 0) break;
        }
    }
}

//
// CborWriteFloat64: a float64 in network byte order.
//
pub fn cbor_write_float64(rt: *Runtime, out: *std.ArrayList(u8), val: f64) void {
    push(rt, out, cbor_float64);
    const bits: u64 = @bitCast(val);
    var shift: u6 = 56;
    while (true) : (shift -= 8) {
        push(rt, out, @truncate(bits >> shift));
        if (shift == 0) break;
    }
}

//
// Reads `count` big-endian bytes at `p`.
//
fn read_big_endian(data: []const u8, p: usize, count: usize) u64 {
    var val: u64 = 0;
    for (data[p .. p + count]) |byte| val = (val << 8) | byte;
    return val;
}

//
// CborReadUint: the argument of the data item at `p`, of any major type.
//
pub fn cbor_read_uint(data: []const u8, p: *usize, val: *u64) bool {
    if (p.* >= data.len) return false;
    const info = data[p.*] & 0x1f;
    p.* += 1;
    if (info <= 23) {
        val.* = info;
        return true;
    }
    const size: usize = switch (info) {
        24 => 1,
        25 => 2,
        26 => 4,
        27 => 8,
        else => return false,
    };
    if (p.* + size > data.len) return false;
    val.* = read_big_endian(data, p.*, size);
    p.* += size;
    return true;
}

//
// CborReadFloat64.
//
pub fn cbor_read_float64(data: []const u8, p: *usize, val: *f64) bool {
    if (p.* >= data.len or data[p.*] != cbor_float64) return false;
    p.* += 1;
    if (p.* + 8 > data.len) return false;
    val.* = @bitCast(read_big_endian(data, p.*, 8));
    p.* += 8;
    return true;
}

//
// CborReadArgument: the argument of a data item that must have major type `major`.
//
pub fn cbor_read_argument(data: []const u8, p: *usize, major: u8, val: *u64) bool {
    if (p.* >= data.len or (data[p.*] & 0xe0) != major) return false;
    return cbor_read_uint(data, p, val);
}

//
// CborReadInt64: an unsigned integer that fits a non-negative int64_t.
//
pub fn cbor_read_int64(data: []const u8, p: *usize, val: *i64) bool {
    var v: u64 = 0;
    if (!cbor_read_argument(data, p, cbor_uint, &v) or v > std.math.maxInt(i64)) return false;
    val.* = @intCast(v);
    return true;
}

//
// CborReadInt32: an unsigned integer that fits a non-negative int32_t.
//
pub fn cbor_read_int32(data: []const u8, p: *usize, val: *i32) bool {
    var v: u64 = 0;
    if (!cbor_read_argument(data, p, cbor_uint, &v) or v > std.math.maxInt(i32)) return false;
    val.* = @intCast(v);
    return true;
}

//
// CborReadNumber: a float64 or an unsigned integer.
//
pub fn cbor_read_number(data: []const u8, p: *usize, val: *f64) bool {
    if (p.* >= data.len) return false;
    if (data[p.*] == cbor_float64) return cbor_read_float64(data, p, val);
    var u: u64 = 0;
    if (!cbor_read_argument(data, p, cbor_uint, &u)) return false;
    val.* = @floatFromInt(u);
    return true;
}

//
// CborSkipItem: skips one well-formed data item and the items nested in it.
//
pub fn cbor_skip_item(data: []const u8, p: *usize, depth: i32) bool {
    if (p.* >= data.len or depth > cbor_max_skip_depth) return false;
    const major = data[p.*] >> 5;
    const info = data[p.*] & 0x1f;
    if (major == 7) {
        var extra: usize = 0;
        if (info <= 23) {
            extra = 0;
        } else if (info <= 27) {
            extra = @as(usize, 1) << @intCast(info - 24);
        } else {
            return false;
        }
        p.* += 1;
        if (data.len - p.* < extra) return false;
        p.* += extra;
        return true;
    }
    var arg: u64 = 0;
    if (!cbor_read_uint(data, p, &arg)) return false;
    switch (major) {
        0, 1 => return true,
        2, 3 => {
            if (arg > data.len - p.*) return false;
            p.* += @intCast(arg);
            return true;
        },
        4, 5 => {
            if (arg > data.len - p.*) return false;
            const items = if (major == 4) arg else arg * 2;
            var i: u64 = 0;
            while (i < items) : (i += 1) {
                if (!cbor_skip_item(data, p, depth + 1)) return false;
            }
            return true;
        },
        6 => return cbor_skip_item(data, p, depth + 1),
        else => return false,
    }
}

//
// Import's mark_seen: records `key` in `seen`, false when it was there already.
//
fn mark_seen(seen: *u64, key: u64) bool {
    const bit = @as(u64, 1) << @intCast(key);
    if (seen.* & bit != 0) return false;
    seen.* |= bit;
    return true;
}

//
// Import's has_key.
//
fn has_key(seen: u64, key: u64) bool {
    return seen & (@as(u64, 1) << @intCast(key)) != 0;
}

// ------------------------------------------------------------------------------------------
// The binding handles: HistogramBase, SlidingWindowHistogram, IntervalHistogram and
// IterationHistogram
// ------------------------------------------------------------------------------------------

//
// Which binding class a handle belongs to.
//
pub const HandleKind = enum { base, sliding_window, interval, iteration };

//
// SlidingWindowHistogram's own state: the chunks in a ring, the generation each holds, the
// spare histogram the first chunk takes, and the rotation.
//
pub const SlidingWindow = struct {
    //
    // kNoGeneration: the generation of a chunk that holds none.
    //
    pub const no_generation: u64 = std.math.maxInt(u64);
    //
    // The options each chunk is made with.
    //
    options: Options,
    //
    // The chunks, null until first used.
    //
    chunks: []?*Histogram,
    //
    // The generation each chunk holds.
    //
    generations: []u64,
    //
    // The histogram the first chunk that needs one takes.
    //
    spare: ?*Histogram,
    //
    // Whether chunks rotate by time rather than by records.
    //
    time_based: bool,
    //
    // The nanoseconds or records each chunk takes.
    //
    rotate_at: u64,
    //
    // The time the window began, uv_hrtime's clock.
    //
    origin: u64,
    //
    // The generation records go to, when the window rotates by records.
    //
    current_generation: u64 = 0,
    //
    // The records in the current chunk.
    //
    records_in_current_chunk: u64 = 0,
    //
    // Whether a record was made since the window began, when it rotates by records.
    //
    has_count_records: bool = false,

    //
    // SlidingWindowHistogram::CurrentTimeGeneration.
    //
    pub fn current_time_generation(self: *const SlidingWindow, rt: *Runtime) u64 {
        const now = platform_module.monotonic_nanoseconds(&rt.platform);
        assert(now >= self.origin);
        return (now - self.origin) / self.rotate_at;
    }

    //
    // SlidingWindowHistogram::GetChunk: the chunk of `generation`, reset or made when it held
    // an older one.
    //
    pub fn get_chunk(self: *SlidingWindow, rt: *Runtime, generation: u64) ?*Histogram {
        const index: usize = @intCast(generation % self.chunks.len);
        if (self.generations[index] == generation) {
            return self.chunks[index].?;
        }
        if (self.chunks[index]) |chunk| {
            chunk.reset(rt);
        } else if (self.spare) |spare| {
            self.chunks[index] = spare;
            self.spare = null;
        } else {
            self.chunks[index] = Histogram.create(rt, self.options) orelse return null;
        }
        self.generations[index] = generation;
        return self.chunks[index].?;
    }

    //
    // SlidingWindowHistogram::RecordValue.
    //
    pub fn record_value(self: *SlidingWindow, rt: *Runtime, value: i64) bool {
        var generation: u64 = undefined;
        if (self.time_based) {
            generation = self.current_time_generation(rt);
        } else if (self.records_in_current_chunk == self.rotate_at) {
            assert(self.current_generation < no_generation - 1);
            generation = self.current_generation + 1;
        } else {
            generation = self.current_generation;
        }
        const chunk = self.get_chunk(rt, generation) orelse return false;
        _ = chunk.record(rt, value);
        if (!self.time_based) {
            if (generation != self.current_generation) {
                self.current_generation = generation;
                self.records_in_current_chunk = 0;
            }
            self.records_in_current_chunk += 1;
            self.has_count_records = true;
        }
        return true;
    }

    //
    // SlidingWindowHistogram::CreateSnapshot: the chunks of the window added together.
    //
    pub fn create_snapshot(self: *const SlidingWindow, rt: *Runtime) ?*Histogram {
        const made = Histogram.create(rt, self.options) orelse return null;
        var current: u64 = undefined;
        if (self.time_based) {
            current = self.current_time_generation(rt);
        } else {
            if (!self.has_count_records) return made;
            current = self.current_generation;
        }
        for (self.generations, 0..) |generation, i| {
            if (generation == no_generation or generation > current or current - generation >= self.chunks.len) {
                continue;
            }
            const chunk = self.chunks[i].?;
            const dropped = made.add(rt, chunk);
            assert(dropped == 0);
        }
        return made;
    }

    //
    // SlidingWindowHistogram::ResetWindow.
    //
    pub fn reset_window(self: *SlidingWindow, rt: *Runtime) void {
        @memset(self.generations, no_generation);
        self.origin = platform_module.monotonic_nanoseconds(&rt.platform);
        self.current_generation = 0;
        self.records_in_current_chunk = 0;
        self.has_count_records = false;
    }
};

//
// The native side of a binding handle, held in a native resource under the handle's private
// slot: the histogram for HistogramBase and the event loop delay handles, the window for
// SlidingWindowHistogram, and the timer or hook state of the delay handles.
//
pub const Handle = struct {
    //
    // The binding class.
    //
    kind: HandleKind,
    //
    // The histogram, one reference held; null for a sliding window.
    //
    histogram: ?*Histogram = null,
    //
    // The sliding window's state.
    //
    window: ?*SlidingWindow = null,
    //
    // HandleHistogramMixin's enabled_.
    //
    enabled: bool = false,
    //
    // IntervalHistogram's interval in milliseconds.
    //
    interval: u64 = 0,
    //
    // IntervalHistogram's uv timer, a runtime timer handle while it runs.
    //
    timer: Value = undefined_value,
    //
    // IterationHistogram's prepare and check times and its poll timeout.
    //
    prepare_time: u64 = 0,
    check_time: u64 = 0,
    timeout: i64 = 0,

    //
    // Gives back the histogram reference and the window, when the handle is collected.
    //
    pub fn release_native(self: *Handle, rt: *Runtime) void {
        if (self.histogram) |held| held.release(rt);
        self.histogram = null;
        if (self.window) |window| {
            const gpa = runtime_state.system_allocator(rt);
            for (window.chunks) |chunk| {
                if (chunk) |held| held.release(rt);
            }
            if (window.spare) |spare| spare.release(rt);
            gpa.free(window.chunks);
            gpa.free(window.generations);
            gpa.destroy(window);
            self.window = null;
        }
    }
};

//
// Returns the private key a handle keeps its native resource under.
//
fn handle_key(rt: *Runtime, state: Value) Thrown!Value {
    return node_shared.state_get(rt, state, "kNative");
}

//
// HistogramImpl::FromJSObject and ASSIGN_OR_RETURN_UNWRAP: the native side of `value`, or null
// when it is no handle.
//
pub fn handle_of(rt: *Runtime, state: Value, value: Value) Thrown!?*Handle {
    if (!value_module.is_object(value)) return null;
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, value, try handle_key(rt, state), &descriptor)) return null;
    return native_resource.get(Handle, descriptor.value);
}

//
// The histogram of the handle a binding method runs on, or null when `this` is no handle.
//
fn this_histogram(rt: *Runtime, call: *const NativeCall) Thrown!?*Histogram {
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return null;
    return held.histogram;
}

//
// Attaches a native side to a new handle object.
//
fn attach(rt: *Runtime, state: Value, made: Value, held: Handle) Thrown!*Handle {
    const resource = native_resource.create(rt, Handle, held);
    object.define_property_with_attributes(rt, made, try handle_key(rt, state), resource, 0);
    return native_resource.get(Handle, resource).?;
}

//
// The names of the instance methods HistogramImpl::AddMethods puts on each handle, in order.
//
const impl_instance_methods = [_][]const u8{
    "count",    "exceeds",    "min",           "max",   "mean", "stddev", "percentile", "skewness",
    "kurtosis", "cdf",        "countAt",       "ewmaMean", "ewmaStddev", "ewmaErrorRate", "reset",
};

//
// Makes the functions of HistogramImpl::AddMethods and of the binding classes, keeping each in
// the state under "native." and its name, and the binding classes under their names.
//
pub fn create_binding(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "kNative", symbol.create_private_name(rt, node_shared.text_value(rt, "HistogramImpl")));
    const Entry = struct { name: []const u8, body: define.NativeBody, length: u32 };
    const instance = [_]Entry{
        .{ .name = "record", .body = base_record, .length = 0 },
        .{ .name = "recordDelta", .body = base_record_delta, .length = 0 },
        .{ .name = "count", .body = impl_count, .length = 0 },
        .{ .name = "exceeds", .body = impl_exceeds, .length = 0 },
        .{ .name = "min", .body = impl_min, .length = 0 },
        .{ .name = "max", .body = impl_max, .length = 0 },
        .{ .name = "mean", .body = impl_mean, .length = 0 },
        .{ .name = "stddev", .body = impl_stddev, .length = 0 },
        .{ .name = "percentile", .body = impl_percentile, .length = 0 },
        .{ .name = "skewness", .body = impl_skewness, .length = 0 },
        .{ .name = "kurtosis", .body = impl_kurtosis, .length = 0 },
        .{ .name = "cdf", .body = impl_cdf, .length = 0 },
        .{ .name = "countAt", .body = impl_count_at, .length = 0 },
        .{ .name = "ewmaMean", .body = impl_ewma_mean, .length = 0 },
        .{ .name = "ewmaStddev", .body = impl_ewma_stddev, .length = 0 },
        .{ .name = "ewmaErrorRate", .body = impl_ewma_error_rate, .length = 0 },
        .{ .name = "reset", .body = impl_reset, .length = 0 },
        .{ .name = "start", .body = handle_start, .length = 0 },
        .{ .name = "stop", .body = handle_stop, .length = 0 },
        .{ .name = "slidingRecord", .body = sliding_record, .length = 0 },
    };
    inline for (instance) |entry| {
        const name = if (comptime std.mem.eql(u8, entry.name, "slidingRecord")) "record" else entry.name;
        const made = define.create_function(rt, entry.body, define.key_of(rt, name), entry.length);
        define.slots_of(made)[0] = state;
        node_shared.state_set(rt, state, "native." ++ entry.name, made);
    }
    // HistogramBase::GetConstructorTemplate: add, subtract, recordCorrected, then AddMethods'
    // prototype methods, then the constructor.
    const base_prototype = object.create_plain_object(rt);
    define_proto(rt, state, base_prototype, "add", base_add);
    define_proto(rt, state, base_prototype, "subtract", base_subtract);
    define_proto(rt, state, base_prototype, "recordCorrected", base_record_corrected);
    define_impl_prototype(rt, state, base_prototype);
    const base = node_shared.create_class(rt, base_new, "Histogram", 0, base_prototype, 0, state);
    // HistogramBase::Initialize: the static import.
    const import_function = define.create_function(rt, impl_import, define.key_of(rt, "import"), 0);
    define.slots_of(import_function)[0] = state;
    object.define_property_with_attributes(rt, base, define.key_of(rt, "import"), import_function, attribute.default_data);
    node_shared.state_set(rt, state, "binding.Histogram", base);
    // SlidingWindowHistogram::Initialize.
    const sliding_prototype = object.create_plain_object(rt);
    define_proto(rt, state, sliding_prototype, "snapshot", sliding_snapshot);
    define_proto(rt, state, sliding_prototype, "reset", sliding_reset);
    const sliding = node_shared.create_class(rt, sliding_new, "SlidingWindowHistogram", 0, sliding_prototype, 0, state);
    node_shared.state_set(rt, state, "binding.SlidingWindowHistogram", sliding);
    // IntervalHistogram and IterationHistogram: a class named Histogram with AddMethods'
    // prototype methods and start and stop on each instance.
    const delay_prototype = object.create_plain_object(rt);
    define_impl_prototype(rt, state, delay_prototype);
    const delay = node_shared.create_class(rt, delay_new, "Histogram", 0, delay_prototype, 0, state);
    node_shared.state_set(rt, state, "binding.DelayHistogram", delay);
}

//
// Defines a prototype method of a binding class, as SetProtoMethod does: writable, enumerable
// and configurable.
//
fn define_proto(rt: *Runtime, state: Value, prototype: Value, comptime name: []const u8, comptime body: define.NativeBody) void {
    const made = define.create_function(rt, body, define.key_of(rt, name), 0);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, define.key_of(rt, name), made, attribute.default_data);
}

//
// The prototype methods HistogramImpl::AddMethods defines, in its order.
//
fn define_impl_prototype(rt: *Runtime, state: Value, prototype: Value) void {
    define_proto(rt, state, prototype, "countBigInt", impl_count_big_int);
    define_proto(rt, state, prototype, "exceedsBigInt", impl_exceeds_big_int);
    define_proto(rt, state, prototype, "minBigInt", impl_min_big_int);
    define_proto(rt, state, prototype, "maxBigInt", impl_max_big_int);
    define_proto(rt, state, prototype, "percentileBigInt", impl_percentile_big_int);
    define_proto(rt, state, prototype, "percentiles", impl_percentiles);
    define_proto(rt, state, prototype, "percentilesBigInt", impl_percentiles_big_int);
    define_proto(rt, state, prototype, "ksTest", impl_ks_test);
    define_proto(rt, state, prototype, "percentilesAt", impl_percentiles_at);
    define_proto(rt, state, prototype, "linearBuckets", impl_linear_buckets);
    define_proto(rt, state, prototype, "logBuckets", impl_log_buckets);
    define_proto(rt, state, prototype, "meanCI", impl_mean_ci);
    define_proto(rt, state, prototype, "welchTest", impl_welch_test);
    define_proto(rt, state, prototype, "mannWhitneyTest", impl_mann_whitney_test);
    define_proto(rt, state, prototype, "cohensD", impl_cohens_d);
    define_proto(rt, state, prototype, "cliffsD", impl_cliffs_d);
    define_proto(rt, state, prototype, "percentileCI", impl_percentile_ci);
    define_proto(rt, state, prototype, "qrde", impl_qrde);
    define_proto(rt, state, prototype, "export", impl_export);
    define_proto(rt, state, prototype, "snapshot", impl_snapshot);
    define_proto(rt, state, prototype, "diff", impl_diff);
    define_proto(rt, state, prototype, "resetCount", impl_reset_count);
}

//
// Puts the instance methods of a handle on it, in the order the instance template holds them.
//
fn define_instance_methods(rt: *Runtime, state: Value, made: Value, comptime names: []const []const u8) Thrown!void {
    inline for (names) |name| {
        const key_name = comptime if (std.mem.eql(u8, name, "slidingRecord")) "record" else name;
        const method = try node_shared.state_get(rt, state, "native." ++ name);
        object.define_property_with_attributes(rt, made, define.key_of(rt, key_name), method, attribute.default_data);
    }
}

//
// The instance methods of a HistogramBase.
//
const base_instance_methods = [_][]const u8{"record"} ++ [_][]const u8{"recordDelta"} ++ impl_instance_methods;

//
// The instance methods of an event loop delay handle: AddMethods', then start and stop.
//
const delay_instance_methods = impl_instance_methods ++ [_][]const u8{ "start", "stop" };

//
// HistogramBase::Create: a new handle object around `histogram`, whose reference it takes.
//
pub fn create_base(rt: *Runtime, state: Value, histogram: *Histogram) Thrown!Value {
    const base = try node_shared.state_get(rt, state, "binding.Histogram");
    const prototype = try node_shared.property(rt, base, "prototype");
    const made = object.create_object(rt, prototype);
    try define_instance_methods(rt, state, made, &base_instance_methods);
    _ = try attach(rt, state, made, .{ .kind = .base, .histogram = histogram });
    return made;
}

//
// Reads a number or bigint argument as the native code takes an int64_t: a bigint by
// Int64Value, null when it is not lossless, and a number by static_cast.
//
fn int64_argument(given: Value) ?i64 {
    if (value_module.is_bigint(given)) {
        return bigint.const_of(given).toInt(i64) catch null;
    }
    return to_int64(value_module.to_number_unchecked(given));
}

//
// THROW_ERR_OUT_OF_RANGE(env, message) of node_errors.h.
//
fn throw_native_out_of_range(rt: *Runtime, message: []const u8) Thrown {
    return node_crypto.throw_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", message);
}

//
// THROW_ERR_INVALID_ARG_VALUE(env, message) of node_errors.h.
//
fn throw_native_invalid_arg_value(rt: *Runtime, message: []const u8) Thrown {
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
}

//
// THROW_ERR_MEMORY_ALLOCATION_FAILED(env) of node_errors.h.
//
fn throw_native_memory_allocation_failed(rt: *Runtime) Thrown {
    return node_crypto.throw_coded_error(rt, "Error", "ERR_MEMORY_ALLOCATION_FAILED", "Failed to allocate memory");
}

//
// HistogramBase::New: new Histogram(lowest, highest, figures, halfLife, threshold).
//
pub fn base_new(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target != undefined_value);
    const state = node_shared.state_of(call);
    var lowest: i64 = 1;
    var highest: i64 = std.math.maxInt(i64);
    const given_lowest = argument(call, 0);
    const given_highest = argument(call, 1);
    if (value_module.is_number(given_lowest)) {
        lowest = to_int64(value_module.to_number_unchecked(given_lowest));
    } else if (value_module.is_bigint(given_lowest)) {
        lowest = bigint.const_of(given_lowest).toInt(i64) catch return throw_native_out_of_range(rt, "options.lowest is out of range");
    }
    if (value_module.is_number(given_highest)) {
        highest = to_int64(value_module.to_number_unchecked(given_highest));
    } else if (value_module.is_bigint(given_highest)) {
        highest = bigint.const_of(given_highest).toInt(i64) catch return throw_native_out_of_range(rt, "options.highest is out of range");
    }
    const figures: i32 = @intCast(@as(u32, @intFromFloat(value_module.to_number_unchecked(argument(call, 2)))));
    var half_life: f64 = 0;
    if (call.arguments.len > 3 and value_module.is_number(argument(call, 3))) {
        half_life = value_module.to_number_unchecked(argument(call, 3));
    }
    var threshold: i64 = 0;
    if (call.arguments.len > 4 and value_module.is_number(argument(call, 4))) {
        threshold = to_int64(value_module.to_number_unchecked(argument(call, 4)));
    }
    const histogram = Histogram.create(rt, .{ .lowest = lowest, .highest = highest, .figures = figures, .half_life = half_life, .threshold = threshold }) orelse {
        return throw_native_invalid_arg_value(rt, "Invalid histogram options");
    };
    const base = try node_shared.state_get(rt, state, "binding.Histogram");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, base, "prototype"));
    const made = object.create_object(rt, prototype);
    try define_instance_methods(rt, state, made, &base_instance_methods);
    _ = try attach(rt, state, made, .{ .kind = .base, .histogram = histogram });
    return made;
}

//
// HistogramBase::Record.
//
pub fn base_record(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = argument(call, 0);
    assert(value_module.is_number(given) or value_module.is_bigint(given));
    const value = int64_argument(given) orelse return throw_native_out_of_range(rt, "value is out of range");
    if (value < 0) return throw_native_out_of_range(rt, "value is out of range");
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .base) return undefined_value;
    _ = held.histogram.?.record(rt, value);
    return undefined_value;
}

//
// HistogramBase::RecordDelta.
//
pub fn base_record_delta(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .base) return undefined_value;
    _ = held.histogram.?.record_delta(rt);
    return undefined_value;
}

//
// The HistogramBase `args[0]` names, after the CHECK that it is one.
//
fn other_base(rt: *Runtime, call: *const NativeCall) Thrown!*Histogram {
    const held = try handle_of(rt, node_shared.state_of(call), argument(call, 0));
    assert(held != null and held.?.kind == .base);
    return held.?.histogram.?;
}

//
// HistogramBase::Add.
//
pub fn base_add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .base) return undefined_value;
    const other = try other_base(rt, call);
    return value_module.from_number(held.histogram.?.add(rt, other));
}

//
// HistogramBase::Subtract.
//
pub fn base_subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .base) return undefined_value;
    const other = try other_base(rt, call);
    return value_module.from_number(held.histogram.?.subtract(rt, other));
}

//
// HistogramBase::RecordCorrected.
//
pub fn base_record_corrected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = int64_argument(argument(call, 0)) orelse return throw_native_out_of_range(rt, "value is out of range");
    if (value < 0) return throw_native_out_of_range(rt, "value is out of range");
    const expected_interval = int64_argument(argument(call, 1)) orelse return throw_native_out_of_range(rt, "expected_interval is out of range");
    if (expected_interval < 1) return throw_native_out_of_range(rt, "expected_interval is out of range");
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .base) return undefined_value;
    _ = held.histogram.?.record_corrected(rt, value, expected_interval);
    return undefined_value;
}

//
// HistogramImpl::GetCount.
//
pub fn impl_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(@floatFromInt(h.count()));
}

//
// Makes a bigint of an unsigned value, BigInt::NewFromUnsigned.
//
fn unsigned_bigint(rt: *Runtime, value: u64) Value {
    var limbs: [2]std.math.big.Limb = undefined;
    const made = std.math.big.int.Mutable.init(&limbs, value);
    return bigint.create_from_const(rt, made.toConst());
}

//
// HistogramImpl::GetCountBigInt.
//
pub fn impl_count_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return unsigned_bigint(rt, h.count());
}

//
// HistogramImpl::GetMin.
//
pub fn impl_min(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(@floatFromInt(h.min()));
}

//
// HistogramImpl::GetMinBigInt.
//
pub fn impl_min_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return bigint.from_integer(rt, h.min());
}

//
// HistogramImpl::GetMax.
//
pub fn impl_max(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(@floatFromInt(h.max()));
}

//
// HistogramImpl::GetMaxBigInt.
//
pub fn impl_max_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return bigint.from_integer(rt, h.max());
}

//
// HistogramImpl::GetMean.
//
pub fn impl_mean(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.mean());
}

//
// HistogramImpl::GetExceeds.
//
pub fn impl_exceeds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(@floatFromInt(h.exceeds));
}

//
// HistogramImpl::GetExceedsBigInt.
//
pub fn impl_exceeds_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return bigint.from_integer(rt, @intCast(h.exceeds));
}

//
// HistogramImpl::GetStddev.
//
pub fn impl_stddev(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.stddev());
}

//
// HistogramImpl::GetPercentile.
//
pub fn impl_percentile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    assert(value_module.is_number(argument(call, 0)));
    return value_module.from_number(@floatFromInt(h.percentile(value_module.to_number_unchecked(argument(call, 0)))));
}

//
// HistogramImpl::GetPercentileBigInt.
//
pub fn impl_percentile_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    assert(value_module.is_number(argument(call, 0)));
    return bigint.from_integer(rt, h.percentile(value_module.to_number_unchecked(argument(call, 0))));
}

//
// Map::Set of the V8 API: Map.prototype.set's own steps, which no program can replace.
//
fn map_set(rt: *Runtime, map: Value, key: Value, value: Value) Thrown!void {
    _ = try node_shared.call_map(rt, map, "set", &.{ key, value });
}

//
// GetPercentiles and GetPercentilesBigInt: fills the Map in args[0] from
// Histogram::Percentiles, the percentile iteration with one tick per half distance.
//
fn fill_percentiles(rt: *Runtime, call: *const NativeCall, big: bool) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const map = argument(call, 0);
    var iter: HdrIter = undefined;
    hdr.hdr_iter_percentile_init(&iter, h.histogram, 1);
    const gpa = runtime_state.system_allocator(rt);
    var entries: std.ArrayList(struct { f64, i64 }) = .empty;
    defer entries.deinit(gpa);
    while (hdr.hdr_iter_next(&iter)) {
        entries.append(gpa, .{ iter.specifics.percentiles.percentile, iter.value }) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    for (entries.items) |entry| {
        const value = if (big) bigint.from_integer(rt, entry[1]) else value_module.from_number(@floatFromInt(entry[1]));
        try map_set(rt, map, value_module.from_number(entry[0]), value);
    }
    return undefined_value;
}

//
// HistogramImpl::GetPercentiles.
//
pub fn impl_percentiles(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return fill_percentiles(rt, call, false);
}

//
// HistogramImpl::GetPercentilesBigInt.
//
pub fn impl_percentiles_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return fill_percentiles(rt, call, true);
}

//
// HistogramImpl::DoReset.
//
pub fn impl_reset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    h.reset(rt);
    return undefined_value;
}

//
// HistogramImpl::GetSkewness.
//
pub fn impl_skewness(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.skewness());
}

//
// HistogramImpl::GetKurtosis.
//
pub fn impl_kurtosis(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.kurtosis());
}

//
// HistogramImpl::GetCdf.
//
pub fn impl_cdf(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    assert(value_module.is_number(argument(call, 0)));
    return value_module.from_number(h.cdf(to_int64(value_module.to_number_unchecked(argument(call, 0)))));
}

//
// HistogramImpl::GetCountAt.
//
pub fn impl_count_at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    assert(value_module.is_number(argument(call, 0)));
    return value_module.from_number(@floatFromInt(h.count_at(to_int64(value_module.to_number_unchecked(argument(call, 0))))));
}

//
// The histogram of the handle in args[0], FromJSObject(args[0]).
//
fn other_histogram(rt: *Runtime, call: *const NativeCall) Thrown!*Histogram {
    const held = try handle_of(rt, node_shared.state_of(call), argument(call, 0));
    assert(held != null and held.?.histogram != null);
    return held.?.histogram.?;
}

//
// HistogramImpl::GetKsTest.
//
pub fn impl_ks_test(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.ks_test(try other_histogram(rt, call)));
}

//
// Array::New of numbers.
//
fn number_array(rt: *Runtime, numbers: []const f64) Thrown!Value {
    const made = node_shared.make_array(rt);
    for (numbers) |item| {
        _ = try node_shared.array_push(rt, made, value_module.from_number(item));
    }
    return made;
}

//
// HistogramImpl::GetMeanCI.
//
pub fn impl_mean_ci(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    assert(value_module.is_number(argument(call, 0)));
    const result = h.mean_ci(value_module.to_number_unchecked(argument(call, 0)));
    return number_array(rt, &.{ result.mean, result.lower, result.upper });
}

//
// HistogramImpl::GetWelchTest.
//
pub fn impl_welch_test(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const other = try other_histogram(rt, call);
    assert(value_module.is_number(argument(call, 1)));
    const result = h.welch_test(other, value_module.to_number_unchecked(argument(call, 1)));
    return number_array(rt, &.{ result.t_statistic, result.degrees_of_freedom, result.p_value, result.ci_lower, result.ci_upper });
}

//
// HistogramImpl::GetMannWhitneyTest.
//
pub fn impl_mann_whitney_test(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const result = h.mann_whitney_test(try other_histogram(rt, call));
    return number_array(rt, &.{ result.u_statistic, result.z_score, result.p_value });
}

//
// HistogramImpl::GetCohensD.
//
pub fn impl_cohens_d(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.cohens_d(try other_histogram(rt, call)));
}

//
// HistogramImpl::GetCliffsD.
//
pub fn impl_cliffs_d(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.cliffs_d(try other_histogram(rt, call)));
}

//
// HistogramImpl::GetPercentileCI.
//
pub fn impl_percentile_ci(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    assert(value_module.is_number(argument(call, 0)));
    assert(value_module.is_number(argument(call, 1)));
    const result = h.percentile_ci(value_module.to_number_unchecked(argument(call, 0)), value_module.to_number_unchecked(argument(call, 1)));
    return number_array(rt, &.{ @floatFromInt(result.value), @floatFromInt(result.lower), @floatFromInt(result.upper) });
}

//
// The elements of a Float64Array, as the binding reads its backing store.
//
fn float64_elements(value: Value) []f64 {
    const typed_array = typed_array_object.typed_array_of(value);
    const buffer = typed_array_object.viewed_buffer(typed_array);
    const all = typed_array_buffer.bytes_of(buffer);
    const offset = typed_array_object.byte_offset_of(typed_array);
    const length = typed_array_object.length_of(typed_array);
    if (length == 0) return &.{};
    const start: [*]f64 = @ptrCast(@alignCast(all.ptr + offset));
    return start[0..length];
}

//
// The bytes of a Uint8Array, as the binding reads its backing store.
//
fn uint8_elements(value: Value) []const u8 {
    const typed_array = typed_array_object.typed_array_of(value);
    if (typed_array_object.is_out_of_bounds(typed_array)) return &.{};
    const buffer = typed_array_object.viewed_buffer(typed_array);
    const all = typed_array_buffer.bytes_of(buffer);
    const offset = typed_array_object.byte_offset_of(typed_array);
    const length = typed_array_object.byte_length_of(typed_array);
    if (length == 0) return &.{};
    return all[offset .. offset + length];
}

//
// ToFloat64Array: a new Float64Array holding `values`.
//
pub fn to_float64_array(rt: *Runtime, values: []const f64) Thrown!Value {
    const size: u64 = values.len * @sizeOf(f64);
    const buffer = try typed_array_buffer.create_buffer(rt, runtime_state.intrinsic(rt, .array_buffer_prototype), size, size, 0);
    const bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    if (values.len > 0) {
        @memcpy(bytes[0..size], std.mem.sliceAsBytes(values));
    }
    return typed_array_object.create_typed_array(rt, runtime_state.intrinsic(rt, .float64_array_prototype), .float64, buffer, 0, values.len, false);
}

//
// A new Uint8Array holding `bytes`, as DoExport makes one.
//
pub fn to_uint8_array(rt: *Runtime, bytes: []const u8) Thrown!Value {
    const buffer = try typed_array_buffer.create_buffer(rt, runtime_state.intrinsic(rt, .array_buffer_prototype), bytes.len, bytes.len, 0);
    const target = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    if (bytes.len > 0) @memcpy(target[0..bytes.len], bytes);
    return typed_array_object.create_typed_array(rt, runtime_state.intrinsic(rt, .uint8_array_prototype), .uint8, buffer, 0, bytes.len, false);
}

//
// HistogramImpl::GetQrde: takes the snapshot source and schedules the QRDE job, returning its
// promise.
//
pub fn impl_qrde(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const input = float64_elements(argument(call, 0));
    assert(input.len >= 2 and input.len <= 1001);
    const dequantization: u32 = @intFromFloat(value_module.to_number_unchecked(argument(call, 1)));
    assert(dequantization <= @intFromEnum(QrdeDequantization.all));
    const cache_snapshot = argument(call, 2) == value_module.true_value;
    const made_promise = promise.create_promise(rt, runtime_state.intrinsic(rt, .promise_prototype));
    var source = h.get_recorded_snapshot_source(rt, cache_snapshot);
    if (source.histogram == null and source.snapshot == null) {
        return throw_native_memory_allocation_failed(rt);
    }
    var cache_target: ?*Histogram = null;
    if (cache_snapshot and !source.cache_hit) {
        cache_target = h.retain();
    }
    const gpa = runtime_state.system_allocator(rt);
    const job = gpa.create(QrdeJob) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    job.* = .{
        .histogram = cache_target,
        .source = source,
        .probabilities = gpa.dupe(f64, input) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory."),
        .dequantization = @enumFromInt(dequantization),
    };
    source = .{};
    // ScheduleWork: the work runs now and AfterThreadPoolWork from an immediate.
    job.do_thread_pool_work(rt);
    const resource = native_resource.create(rt, QrdeJobRef, .{ .job = job });
    const after = define.create_function(rt, qrde_after_thread_pool_work, node_shared.text_value(rt, ""), 0);
    define.slots_of(after)[0] = state;
    define.slots_of(after)[1] = made_promise;
    define.slots_of(after)[2] = resource;
    _ = event_loop.queue_immediate(rt, after, undefined_value);
    return made_promise;
}

//
// QrdeJob: the QRDE of a snapshot, worked out off the JavaScript side.
//
pub const QrdeJob = struct {
    //
    // The histogram to cache the snapshot in, one reference held.
    //
    histogram: ?*Histogram,
    //
    // Where the snapshot comes from.
    //
    source: RecordedSnapshotSource,
    //
    // The snapshot, one reference held.
    //
    snapshot: ?*RecordedSnapshot = null,
    //
    // The probabilities.
    //
    probabilities: []f64,
    //
    // How the values are spread.
    //
    dequantization: QrdeDequantization,
    //
    // The result.
    //
    result: QrdeResult = .{},

    //
    // QrdeJob::DoThreadPoolWork.
    //
    pub fn do_thread_pool_work(self: *QrdeJob, rt: *Runtime) void {
        if (self.source.snapshot) |snapshot| {
            self.snapshot = snapshot;
            self.source.snapshot = null;
        } else {
            self.snapshot = build_recorded_snapshot(rt, self.source.histogram.?);
            hdr.hdr_close(self.source.histogram.?);
            self.source.histogram = null;
        }
        if (self.histogram) |held| {
            held.cache_recorded_snapshot(rt, self.source.generation, self.snapshot.?);
            held.release(rt);
            self.histogram = null;
        }
        self.result = calculate_qrde(rt, self.snapshot.?, self.probabilities, self.dequantization);
    }

    //
    // Frees what the job holds.
    //
    pub fn deinit(self: *QrdeJob, rt: *Runtime) void {
        const gpa = runtime_state.system_allocator(rt);
        if (self.histogram) |held| held.release(rt);
        if (self.source.histogram) |copy| hdr.hdr_close(copy);
        if (self.source.snapshot) |snapshot| snapshot.release(rt);
        if (self.snapshot) |snapshot| snapshot.release(rt);
        self.result.deinit(rt);
        gpa.free(self.probabilities);
    }
};

//
// The native resource that owns a scheduled QRDE job until its after-work runs.
//
pub const QrdeJobRef = struct {
    //
    // The job.
    //
    job: ?*QrdeJob,

    //
    // Frees the job when the resource goes before the after-work ran.
    //
    pub fn release_native(self: *QrdeJobRef, rt: *Runtime) void {
        if (self.job) |job| {
            job.deinit(rt);
            runtime_state.system_allocator(rt).destroy(job);
            self.job = null;
        }
    }
};

//
// QrdeJob::AfterThreadPoolWork: resolves the promise with the result object.
//
pub fn qrde_after_thread_pool_work(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const made_promise = slots[1];
    const resource = slots[2];
    const ref = native_resource.get(QrdeJobRef, resource).?;
    const job = ref.job.?;
    const snapshot = job.snapshot.?;
    const result = object.create_object(rt, null_value);
    const names = [_][]const u8{ "probabilities", "quantiles", "densities", "count", "bucketCount", "corrections", "dequantize" };
    const values = [_]Value{
        try to_float64_array(rt, job.probabilities),
        try to_float64_array(rt, job.result.quantiles.items),
        try to_float64_array(rt, job.result.densities.items),
        bigint.from_integer(rt, snapshot.total_count),
        value_module.from_number(@floatFromInt(snapshot.buckets.items.len)),
        value_module.from_number(@floatFromInt(job.result.corrections)),
        node_shared.text_value(rt, qrde_dequantization_name(job.dequantization)),
    };
    for (names, values) |name, value| {
        try object.create_data_property_or_throw(rt, result, define.key_of(rt, name), value);
    }
    native_resource.release(rt, resource);
    promise.resolve_promise(rt, made_promise, result);
    return undefined_value;
}

//
// HistogramImpl::GetEwmaMean.
//
pub fn impl_ewma_mean(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.ewma_mean_value());
}

//
// HistogramImpl::GetEwmaStddev.
//
pub fn impl_ewma_stddev(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.ewma_stddev_value());
}

//
// HistogramImpl::GetEwmaErrorRate.
//
pub fn impl_ewma_error_rate(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(h.ewma_error_rate_value());
}

//
// HistogramImpl::DoExport.
//
pub fn impl_export(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const gpa = runtime_state.system_allocator(rt);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    h.export_bytes(rt, &out);
    return to_uint8_array(rt, out.items);
}

//
// Whether `value` is a Uint8Array, V8's IsUint8Array.
//
pub fn is_uint8_array(value: Value) bool {
    if (!value_module.is_object(value) or object_layout.class_of(value) != .typed_array) return false;
    return typed_array_object.element_type_of(typed_array_object.typed_array_of(value)) == .uint8;
}

//
// HistogramImpl::DoImport.
//
pub fn impl_import(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = argument(call, 0);
    if (!is_uint8_array(data)) {
        return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "data must be a Uint8Array");
    }
    const histogram = Histogram.import(rt, uint8_elements(data)) orelse {
        return throw_native_invalid_arg_value(rt, "Invalid histogram export data");
    };
    return create_base(rt, state, histogram);
}

//
// HistogramImpl::DoSnapshot.
//
pub fn impl_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const snapshot = h.clone(rt) orelse return throw_native_memory_allocation_failed(rt);
    return create_base(rt, state, snapshot);
}

//
// HistogramImpl::DoDiff.
//
pub fn impl_diff(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const other = try other_histogram(rt, call);
    var failure: DiffError = .none;
    const made = h.diff(rt, other, &failure);
    switch (failure) {
        .none => {},
        .out_of_memory => return throw_native_memory_allocation_failed(rt),
        .incompatible => return throw_native_invalid_arg_value(rt, "other must have the same configuration as the histogram"),
        .reset => return node_crypto.throw_coded_error(rt, "Error", "ERR_INVALID_STATE", "Values were removed from the histogram after other was taken"),
        .not_earlier => return throw_native_invalid_arg_value(rt, "other contains values that are not in the histogram"),
    }
    return create_base(rt, state, made.?);
}

//
// HistogramImpl::GetResetCount.
//
pub fn impl_reset_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    return value_module.from_number(@floatFromInt(h.reset_count));
}

//
// HistogramImpl::GetPercentilesAt.
//
pub fn impl_percentiles_at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const map = argument(call, 0);
    const percentiles = float64_elements(argument(call, 1));
    const gpa = runtime_state.system_allocator(rt);
    const values = gpa.alloc(i64, percentiles.len) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(values);
    @memset(values, 0);
    h.percentiles_at(percentiles, values);
    for (percentiles, values) |pct, value| {
        try map_set(rt, map, value_module.from_number(pct), value_module.from_number(@floatFromInt(value)));
    }
    return undefined_value;
}

//
// GetLinearBuckets and GetLogBuckets: fills `map` from an iteration's values and the counts
// each step added.
//
fn fill_buckets(rt: *Runtime, map: Value, iter: *HdrIter, comptime linear: bool) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var entries: std.ArrayList(struct { i64, i64 }) = .empty;
    defer entries.deinit(gpa);
    while (hdr.hdr_iter_next(iter)) {
        const added = if (linear) iter.specifics.linear.count_added_in_this_iteration_step else iter.specifics.log.count_added_in_this_iteration_step;
        entries.append(gpa, .{ iter.value, added }) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    for (entries.items) |entry| {
        try map_set(rt, map, value_module.from_number(@floatFromInt(entry[0])), value_module.from_number(@floatFromInt(entry[1])));
    }
}

//
// HistogramImpl::GetLinearBuckets.
//
pub fn impl_linear_buckets(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const step_size = to_int64(value_module.to_number_unchecked(argument(call, 0)));
    var iter: HdrIter = undefined;
    hdr.hdr_iter_linear_init(&iter, h.histogram, step_size);
    try fill_buckets(rt, argument(call, 1), &iter, true);
    return undefined_value;
}

//
// HistogramImpl::GetLogBuckets.
//
pub fn impl_log_buckets(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const h = try this_histogram(rt, call) orelse return undefined_value;
    const first_bucket = to_int64(value_module.to_number_unchecked(argument(call, 0)));
    const log_base = value_module.to_number_unchecked(argument(call, 1));
    var iter: HdrIter = undefined;
    hdr.hdr_iter_log_init(&iter, h.histogram, first_bucket, log_base);
    try fill_buckets(rt, argument(call, 2), &iter, false);
    return undefined_value;
}

//
// SlidingWindowHistogram::New: new SlidingWindowHistogram(lowest, highest, figures, chunks,
// timeBased, rotateAt).
//
pub fn sliding_new(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target != undefined_value);
    const state = node_shared.state_of(call);
    var lowest: i64 = 1;
    var highest: i64 = std.math.maxInt(i64);
    const given_lowest = argument(call, 0);
    const given_highest = argument(call, 1);
    if (value_module.is_number(given_lowest)) {
        lowest = to_int64(value_module.to_number_unchecked(given_lowest));
    } else {
        lowest = bigint.const_of(given_lowest).toInt(i64) catch return throw_native_out_of_range(rt, "options.lowest is out of range");
    }
    if (value_module.is_number(given_highest)) {
        highest = to_int64(value_module.to_number_unchecked(given_highest));
    } else {
        highest = bigint.const_of(given_highest).toInt(i64) catch return throw_native_out_of_range(rt, "options.highest is out of range");
    }
    const figures: i32 = @intCast(@as(u32, @intFromFloat(value_module.to_number_unchecked(argument(call, 2)))));
    const chunk_count: u32 = @intFromFloat(value_module.to_number_unchecked(argument(call, 3)));
    if (chunk_count == 0) return throw_native_out_of_range(rt, "options.chunks is out of range");
    const rotate_at = bigint.const_of(argument(call, 5)).toInt(u64) catch 0;
    if (rotate_at == 0) return throw_native_out_of_range(rt, "rotation interval is out of range");
    const options: Options = .{ .lowest = lowest, .highest = highest, .figures = figures };
    const spare = Histogram.create(rt, options) orelse return throw_native_invalid_arg_value(rt, "Invalid histogram options");
    const gpa = runtime_state.system_allocator(rt);
    const window = gpa.create(SlidingWindow) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    const chunks = gpa.alloc(?*Histogram, chunk_count) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    @memset(chunks, null);
    const generations = gpa.alloc(u64, chunk_count) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    @memset(generations, SlidingWindow.no_generation);
    window.* = .{
        .options = options,
        .chunks = chunks,
        .generations = generations,
        .spare = spare,
        .time_based = argument(call, 4) == value_module.true_value,
        .rotate_at = rotate_at,
        .origin = platform_module.monotonic_nanoseconds(&rt.platform),
    };
    const sliding = try node_shared.state_get(rt, state, "binding.SlidingWindowHistogram");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, sliding, "prototype"));
    const made = object.create_object(rt, prototype);
    try define_instance_methods(rt, state, made, &.{"slidingRecord"});
    _ = try attach(rt, state, made, .{ .kind = .sliding_window, .window = window });
    return made;
}

//
// SlidingWindowHistogram::Record.
//
pub fn sliding_record(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = argument(call, 0);
    assert(value_module.is_number(given) or value_module.is_bigint(given));
    const value = int64_argument(given) orelse return throw_native_out_of_range(rt, "value is out of range");
    if (value < 0) return throw_native_out_of_range(rt, "value is out of range");
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .sliding_window) return undefined_value;
    if (!held.window.?.record_value(rt, value)) return throw_native_memory_allocation_failed(rt);
    return undefined_value;
}

//
// SlidingWindowHistogram::Snapshot.
//
pub fn sliding_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try handle_of(rt, state, call.this) orelse return undefined_value;
    if (held.kind != .sliding_window) return undefined_value;
    const snapshot = held.window.?.create_snapshot(rt) orelse return throw_native_memory_allocation_failed(rt);
    return create_base(rt, state, snapshot);
}

//
// SlidingWindowHistogram::Reset.
//
pub fn sliding_reset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    if (held.kind != .sliding_window) return undefined_value;
    held.window.?.reset_window(rt);
    return undefined_value;
}

//
// The constructor of the event loop delay handles' class: NewFunctionTemplate(isolate,
// nullptr), whose call does nothing but make the object.
//
pub fn delay_new(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// createELDHistogram of src/node_perf.cc: an IterationHistogram when `sample_per_iteration`
// is set, otherwise an IntervalHistogram recording the delay every `interval` milliseconds.
//
pub fn create_eld_histogram(rt: *Runtime, state: Value, interval: i64, sample_per_iteration: bool, lowest_value: Value, highest_value: Value, figures: u32) Thrown!Value {
    assert(interval > 0);
    const lowest = bigint.const_of(lowest_value).toInt(i64) catch unreachable;
    const highest = bigint.const_of(highest_value).toInt(i64) catch unreachable;
    const histogram = Histogram.create(rt, .{ .lowest = lowest, .highest = highest, .figures = @intCast(figures) }) orelse {
        return throw_native_invalid_arg_value(rt, "Invalid histogram options");
    };
    const delay = try node_shared.state_get(rt, state, "binding.DelayHistogram");
    const prototype = try node_shared.property(rt, delay, "prototype");
    const made = object.create_object(rt, prototype);
    try define_instance_methods(rt, state, made, &delay_instance_methods);
    if (sample_per_iteration) {
        _ = try attach(rt, state, made, .{ .kind = .iteration, .histogram = histogram });
    } else {
        _ = try attach(rt, state, made, .{ .kind = .interval, .histogram = histogram, .interval = @intCast(interval) });
    }
    return made;
}

//
// HandleHistogramMixin::Start: OnStart of the handle's class, resetting the histogram when
// args[0] is true.
//
pub fn handle_start(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try handle_of(rt, state, call.this) orelse return undefined_value;
    const reset = argument(call, 0) == value_module.true_value;
    switch (held.kind) {
        .interval => {
            // IntervalHistogram::OnStart.
            if (held.enabled) return undefined_value;
            held.enabled = true;
            if (reset) held.histogram.?.reset(rt);
            const tick = define.create_function(rt, interval_timer_cb, node_shared.text_value(rt, ""), 0);
            define.slots_of(tick)[0] = state;
            define.slots_of(tick)[1] = call.this;
            held.timer = event_loop.start_timer(rt, tick, @floatFromInt(held.interval), undefined_value, true);
            event_loop.set_timer_referenced(rt, held.timer, false);
        },
        .iteration => {
            // IterationHistogram::OnStart, without the prepare and check hooks the event loop
            // does not have yet.
            if (held.enabled) return undefined_value;
            held.enabled = true;
            if (reset) held.histogram.?.reset(rt);
            held.check_time = platform_module.monotonic_nanoseconds(&rt.platform);
            held.prepare_time = held.check_time;
            held.timeout = 0;
        },
        else => {},
    }
    return undefined_value;
}

//
// HandleHistogramMixin::Stop: OnStop of the handle's class.
//
pub fn handle_stop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try handle_of(rt, node_shared.state_of(call), call.this) orelse return undefined_value;
    switch (held.kind) {
        .interval => {
            if (!held.enabled) return undefined_value;
            held.enabled = false;
            event_loop.clear_timer(rt, held.timer);
            held.timer = undefined_value;
        },
        .iteration => {
            if (!held.enabled) return undefined_value;
            held.enabled = false;
        },
        else => {},
    }
    return undefined_value;
}

//
// IntervalHistogram::TimerCB with createELDHistogram's on_interval: records the delta since
// the last tick.
//
pub fn interval_timer_cb(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = define.slots_of(call.callee)[1];
    const held = try handle_of(rt, state, handle) orelse return undefined_value;
    _ = held.histogram.?.record_delta(rt);
    return undefined_value;
}

// ------------------------------------------------------------------------------------------
// lib/internal/histogram.js
// ------------------------------------------------------------------------------------------

//
// Fills node:internal/histogram's exports. Its one dependency is node:internal/errors.
//
pub fn evaluate_histogram(rt: *Runtime, index: u64) Thrown!void {
    _ = try node_modules.dependency_export(rt, index, 0, "codes");
    const state = try create_module(rt);
    for (export_names) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.state_get(rt, state, name));
    }
}

//
// Makes the module's binding, symbols, classes and functions and returns its state.
//
pub fn create_module(rt: *Runtime) Thrown!Value {
    note_platform(rt);
    const state = node_shared.make_state(rt);
    try create_binding(rt, state);
    // const kDestroy = Symbol('kDestroy'); and the others.
    const symbols = [_][]const u8{ "kDestroy", "kHandle", "kRecordable", "kSlidingWindowHandle", "kSkipThrow" };
    for (symbols) |name| {
        node_shared.state_set(rt, state, name, symbol.create_symbol(rt, node_shared.text_value(rt, name)));
    }
    // kClone and kDeserialize of internal/worker/js_transferable, V8 private symbols.
    node_shared.state_set(rt, state, "kClone", symbol.create_private_name(rt, node_shared.text_value(rt, "messaging_clone_symbol")));
    node_shared.state_set(rt, state, "kDeserialize", symbol.create_private_name(rt, node_shared.text_value(rt, "messaging_deserialize_symbol")));
    // kEmptyObject of internal/util: ObjectFreeze({ __proto__: null }).
    const empty = object.create_object(rt, null_value);
    _ = try object.set_integrity_level(rt, empty, true);
    node_shared.state_set(rt, state, "kEmptyObject", empty);
    // const kMaxInt64 = 9_223_372_036_854_775_807n;
    node_shared.state_set(rt, state, "kMaxInt64", bigint.from_integer(rt, std.math.maxInt(i64)));
    const histogram_class = try create_histogram_class(rt, state);
    node_shared.state_set(rt, state, "Histogram", histogram_class);
    node_shared.state_set(rt, state, "RecordableHistogram", try create_recordable_class(rt, state, histogram_class));
    node_shared.state_set(rt, state, "SlidingWindowHistogram", create_sliding_class(rt, state));
    const cloned = node_shared.make_plain_function(rt, cloned_histogram, "ClonedHistogram", 1, state);
    try define_noop_deserialize(rt, state, cloned);
    node_shared.state_set(rt, state, "ClonedHistogram", cloned);
    const cloned_recordable = node_shared.make_plain_function(rt, cloned_recordable_histogram, "ClonedRecordableHistogram", 1, state);
    try define_noop_deserialize(rt, state, cloned_recordable);
    node_shared.state_set(rt, state, "ClonedRecordableHistogram", cloned_recordable);
    node_shared.state_set(rt, state, "isHistogram", node_shared.make_plain_function(rt, is_histogram_body, "isHistogram", 1, state));
    node_shared.state_set(rt, state, "validateHistogramOptions", node_shared.make_plain_function(rt, validate_histogram_options_body, "validateHistogramOptions", 3, state));
    node_shared.state_set(rt, state, "createHistogram", node_shared.make_plain_function(rt, create_histogram_body, "createHistogram", 0, state));
    node_shared.state_set(rt, state, "createSlidingWindowHistogram", node_shared.make_plain_function(rt, create_sliding_window_histogram_body, "createSlidingWindowHistogram", 1, state));
    node_shared.state_set(rt, state, "importHistogram", node_shared.make_plain_function(rt, import_histogram_body, "importHistogram", 1, state));
    return state;
}

//
// `X.prototype[kDeserialize] = () => { };` for ClonedHistogram and ClonedRecordableHistogram.
//
fn define_noop_deserialize(rt: *Runtime, state: Value, made: Value) Thrown!void {
    const prototype = try node_shared.property(rt, made, "prototype");
    const noop = define.create_function(rt, noop_body, node_shared.text_value(rt, ""), 0);
    _ = try object.set(rt, prototype, try node_shared.state_get(rt, state, "kDeserialize"), noop, prototype);
}

//
// An arrow function that does nothing.
//
fn noop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// new ERR_X(...arguments) of node:internal/errors, thrown.
//
fn throw_code(rt: *Runtime, code: []const u8, arguments: []const Value) Thrown {
    return node_errors.throw_code(rt, code, arguments);
}

//
// Calls the validator `name` of node:internal/validators with `arguments`.
//
pub fn validate(rt: *Runtime, name: []const u8, arguments: []const Value) Thrown!void {
    const validator = try node_shared.state_get(rt, node_errors.module_state(rt), name);
    _ = try function.call(rt, validator, undefined_value, arguments);
}

//
// A string value.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// A number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// `value[key]` for the symbol the state holds under `key_name`.
//
fn get_symbol(rt: *Runtime, state: Value, value: Value, key_name: []const u8) Thrown!Value {
    const key = try node_shared.state_get(rt, state, key_name);
    if (value_module.is_nullish(value)) {
        return @import("../errors.zig").throw_property_of_nullish(rt, value, key, "read");
    }
    return object.get_property(rt, try conversions.to_object(rt, value), key);
}

//
// `target[key] = value` for the symbol the state holds under `key_name`.
//
fn set_symbol(rt: *Runtime, state: Value, target: Value, key_name: []const u8, value: Value) Thrown!void {
    _ = try object.set(rt, target, try node_shared.state_get(rt, state, key_name), value, target);
}

//
// isHistogram(object): `object?.[kHandle] !== undefined`.
//
pub fn is_histogram(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    if (value_module.is_nullish(value)) return false;
    return try get_symbol(rt, state, value, "kHandle") != undefined_value;
}

//
// The isHistogram function.
//
fn is_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(try is_histogram(rt, node_shared.state_of(call), argument(call, 0)));
}

//
// The member list of class Histogram, in its order: getters, methods and the accessor-less
// symbol methods.
//
const Member = struct { name: []const u8, getter: ?define.NativeBody = null, method: ?define.NativeBody = null, length: u32 = 0 };

//
// The members of class Histogram, in the order the class body defines them.
//
const histogram_members = [_]Member{
    .{ .name = "count", .getter = get_count },
    .{ .name = "countBigInt", .getter = get_count_big_int },
    .{ .name = "ccdf", .method = ccdf_method, .length = 1 },
    .{ .name = "cdf", .method = cdf_method, .length = 1 },
    .{ .name = "countAt", .method = count_at_method, .length = 1 },
    .{ .name = "min", .getter = get_min },
    .{ .name = "minBigInt", .getter = get_min_big_int },
    .{ .name = "max", .getter = get_max },
    .{ .name = "maxBigInt", .getter = get_max_big_int },
    .{ .name = "mean", .getter = get_mean },
    .{ .name = "meanCI", .method = mean_ci_method, .length = 0 },
    .{ .name = "exceeds", .getter = get_exceeds },
    .{ .name = "exceedsBigInt", .getter = get_exceeds_big_int },
    .{ .name = "export", .method = export_method, .length = 0 },
    .{ .name = "ewmaMean", .getter = get_ewma_mean },
    .{ .name = "ewmaStddev", .getter = get_ewma_stddev },
    .{ .name = "ewmaErrorRate", .getter = get_ewma_error_rate },
    .{ .name = "burnRate", .method = burn_rate_method, .length = 1 },
    .{ .name = "ksTest", .method = ks_test_method, .length = 1 },
    .{ .name = "welchTest", .method = welch_test_method, .length = 1 },
    .{ .name = "mannWhitneyTest", .method = mann_whitney_test_method, .length = 1 },
    .{ .name = "cohensD", .method = cohens_d_method, .length = 1 },
    .{ .name = "cliffsD", .method = cliffs_d_method, .length = 1 },
    .{ .name = "kurtosis", .getter = get_kurtosis },
    .{ .name = "linearBuckets", .method = linear_buckets_method, .length = 1 },
    .{ .name = "logBuckets", .method = log_buckets_method, .length = 2 },
    .{ .name = "skewness", .getter = get_skewness },
    .{ .name = "stddev", .getter = get_stddev },
    .{ .name = "percentile", .method = percentile_method, .length = 1 },
    .{ .name = "percentileBigInt", .method = percentile_big_int_method, .length = 1 },
    .{ .name = "percentileCI", .method = percentile_ci_method, .length = 1 },
    .{ .name = "percentiles", .getter = get_percentiles },
    .{ .name = "percentilesBigInt", .getter = get_percentiles_big_int },
    .{ .name = "percentilesAt", .method = percentiles_at_method, .length = 1 },
    .{ .name = "qrde", .method = qrde_method, .length = 0 },
    .{ .name = "reset", .method = reset_method, .length = 0 },
    .{ .name = "resetCount", .getter = get_reset_count },
    .{ .name = "snapshot", .method = snapshot_method, .length = 0 },
    .{ .name = "diff", .method = diff_method, .length = 1 },
    .{ .name = "toJSON", .method = to_json_method, .length = 0 },
};

//
// Defines the members of a class body on `prototype`: getters as accessors and methods as
// data properties, none enumerable.
//
fn define_members(rt: *Runtime, state: Value, prototype: Value, comptime members: []const Member) void {
    inline for (members) |member| {
        if (member.getter) |getter| {
            node_shared.define_accessor_on(rt, prototype, member.name, getter, null, state, false);
        } else {
            _ = node_shared.define_method_on(rt, prototype, member.name, member.method.?, member.length, state, false);
        }
    }
}

//
// class Histogram, with its [kInspect], getters, methods, [kClone] and [kDeserialize].
//
pub fn create_histogram_class(rt: *Runtime, state: Value) Thrown!Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(rt, histogram_constructor, "Histogram", 0, prototype, 0, state);
    const inspect_key = try node_url.inspect_custom_key(rt);
    const inspect_function = define.create_function(rt, histogram_inspect, define.key_of(rt, "[nodejs.util.inspect.custom]"), 2);
    define.slots_of(inspect_function)[0] = state;
    object.define_property_with_attributes(rt, prototype, inspect_key, inspect_function, attribute.writable | attribute.configurable);
    define_members(rt, state, prototype, &histogram_members);
    try define_symbol_method(rt, state, prototype, "kClone", histogram_clone, "[messaging_clone_symbol]", 0);
    try define_symbol_method(rt, state, prototype, "kDeserialize", histogram_deserialize, "[messaging_deserialize_symbol]", 1);
    return constructor;
}

//
// Defines a method under the symbol the state holds under `key_name`.
//
fn define_symbol_method(rt: *Runtime, state: Value, prototype: Value, key_name: []const u8, comptime body: define.NativeBody, name: []const u8, length: u32) Thrown!void {
    const made = define.create_function(rt, body, define.key_of(rt, name), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, try node_shared.state_get(rt, state, key_name), made, attribute.writable | attribute.configurable);
}

//
// constructor(skipThrowSymbol = undefined) of class Histogram.
//
pub fn histogram_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Histogram");
    const state = node_shared.state_of(call);
    if (argument(call, 0) != try node_shared.state_get(rt, state, "kSkipThrow")) {
        return throw_code(rt, "ERR_ILLEGAL_CONSTRUCTOR", &.{});
    }
    const histogram_class = try node_shared.state_get(rt, state, "Histogram");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, histogram_class, "prototype"));
    return object.create_object(rt, prototype);
}

//
// [kInspect](depth, options) of class Histogram.
//
pub fn histogram_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const depth = argument(call, 0);
    const options = argument(call, 1);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    if (!value_module.is_number(depth) and !value_module.is_nullish(depth)) {
        if (try conversions.to_number(rt, depth) < 0) return call.this;
    }
    const opts = object.create_plain_object(rt);
    try @import("node-util.zig").copy_data_properties(rt, opts, options);
    const given_depth = try object.get_property(rt, try conversions.to_object(rt, options), define.key_of(rt, "depth"));
    var next_depth = null_value;
    if (!value_module.is_nullish(given_depth)) {
        next_depth = try operators.numeric(rt, .subtract, given_depth, number(1));
    }
    try object.create_data_property_or_throw(rt, opts, define.key_of(rt, "depth"), next_depth);
    const shown_names = [_][]const u8{ "min", "max", "mean", "exceeds", "stddev", "skewness", "kurtosis", "count", "percentiles" };
    const summary = object.create_plain_object(rt);
    for (shown_names) |name| {
        try object.create_data_property_or_throw(rt, summary, define.key_of(rt, name), try node_shared.property(rt, try conversions.to_object(rt, call.this), name));
    }
    const inspect = try node_shared.state_get(rt, node_errors.module_state(rt), "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ summary, opts });
    return string.concat(rt, text(rt, "Histogram "), try conversions.to_string(rt, shown));
}

//
// `if (!isHistogram(this)) throw new ERR_INVALID_THIS('Histogram');` and `this[kHandle]`.
//
fn histogram_handle(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!try is_histogram(rt, state, call.this)) {
        return throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, "Histogram")});
    }
    return get_symbol(rt, state, call.this, "kHandle");
}

//
// `this[kHandle]?.name(...arguments)`: undefined when the handle is nullish.
//
fn call_handle(rt: *Runtime, handle: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    if (value_module.is_nullish(handle)) return undefined_value;
    return node_shared.call_method(rt, handle, name, arguments);
}

//
// A getter that is `return this[kHandle]?.name();`.
//
fn handle_getter(comptime name: []const u8) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const handle = try histogram_handle(rt, call);
            return call_handle(rt, handle, name, &.{});
        }
    }.body;
}

const get_count = handle_getter("count");
const get_count_big_int = handle_getter("countBigInt");
const get_min = handle_getter("min");
const get_min_big_int = handle_getter("minBigInt");
const get_max = handle_getter("max");
const get_max_big_int = handle_getter("maxBigInt");
const get_mean = handle_getter("mean");
const get_exceeds = handle_getter("exceeds");
const get_exceeds_big_int = handle_getter("exceedsBigInt");
const get_ewma_mean = handle_getter("ewmaMean");
const get_ewma_stddev = handle_getter("ewmaStddev");
const get_ewma_error_rate = handle_getter("ewmaErrorRate");
const get_kurtosis = handle_getter("kurtosis");
const get_skewness = handle_getter("skewness");
const get_stddev = handle_getter("stddev");
const get_reset_count = handle_getter("resetCount");

//
// A method that is `return this[kHandle]?.name();`.
//
const export_method = handle_getter("export");

//
// reset(): `this[kHandle]?.reset();`.
//
fn reset_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    _ = try call_handle(rt, handle, "reset", &.{});
    return undefined_value;
}

//
// ccdf(value): `1 - this[kHandle]?.cdf(value)`.
//
fn ccdf_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const value = argument(call, 0);
    try validate(rt, "validateNumber", &.{ value, text(rt, "value") });
    const cdf_value = try call_handle(rt, handle, "cdf", &.{value});
    return operators.numeric(rt, .subtract, number(1), cdf_value);
}

//
// cdf(value).
//
fn cdf_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const value = argument(call, 0);
    try validate(rt, "validateNumber", &.{ value, text(rt, "value") });
    return call_handle(rt, handle, "cdf", &.{value});
}

//
// countAt(value).
//
fn count_at_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const value = argument(call, 0);
    try validate(rt, "validateNumber", &.{ value, text(rt, "value") });
    return call_handle(rt, handle, "countAt", &.{value});
}

//
// `options = kEmptyObject`, validateObject(options, 'options') and
// `const { confidence = 0.95 } = options;` with its checks.
//
fn confidence_option(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    var options = given;
    if (options == undefined_value) options = try node_shared.state_get(rt, state, "kEmptyObject");
    try validate(rt, "validateObject", &.{ options, text(rt, "options") });
    var confidence = try object.get_property(rt, options, define.key_of(rt, "confidence"));
    if (confidence == undefined_value) confidence = number(0.95);
    try validate(rt, "validateNumber", &.{ confidence, text(rt, "options.confidence") });
    const c = value_module.to_number_unchecked(confidence);
    if (std.math.isNan(c) or c <= 0 or c >= 1) {
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.confidence"), text(rt, "> 0 && < 1"), confidence });
    }
    return confidence;
}

//
// Makes `{ __proto__: null, names[0]: result[0], ... }` from a result array.
//
fn null_object_from(rt: *Runtime, result: Value, comptime names: []const []const u8) Thrown!Value {
    const made = object.create_object(rt, null_value);
    inline for (names, 0..) |name, index| {
        const value = try object.get_property(rt, result, object.key_from_number(rt, @floatFromInt(index)));
        try object.create_data_property_or_throw(rt, made, define.key_of(rt, name), value);
    }
    return made;
}

//
// meanCI(options = kEmptyObject).
//
fn mean_ci_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const confidence = try confidence_option(rt, node_shared.state_of(call), argument(call, 0));
    const result = try call_handle(rt, handle, "meanCI", &.{confidence});
    if (result == undefined_value) return undefined_value;
    return null_object_from(rt, result, &.{ "mean", "lower", "upper" });
}

//
// burnRate(sloTarget).
//
fn burn_rate_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const slo_target = argument(call, 0);
    try validate(rt, "validateNumber", &.{ slo_target, text(rt, "sloTarget") });
    const target = value_module.to_number_unchecked(slo_target);
    if (std.math.isNan(target) or target <= 0 or target >= 1) {
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "sloTarget"), text(rt, "> 0 && < 1"), slo_target });
    }
    const error_rate = try call_handle(rt, handle, "ewmaErrorRate", &.{});
    if (error_rate == undefined_value) return undefined_value;
    const error_budget = 1 - target;
    return operators.numeric(rt, .divide, error_rate, number(error_budget));
}

//
// `if (!isHistogram(other)) throw new ERR_INVALID_ARG_TYPE('other', 'Histogram', other);` and
// `other[kHandle]`.
//
fn other_handle(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const other = argument(call, 0);
    if (!try is_histogram(rt, state, other)) {
        return throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "other"), text(rt, "Histogram"), other });
    }
    return get_symbol(rt, state, other, "kHandle");
}

//
// ksTest(other).
//
fn ks_test_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const other = try other_handle(rt, call);
    return call_handle(rt, handle, "ksTest", &.{other});
}

//
// welchTest(other, options = kEmptyObject).
//
fn welch_test_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const other = try other_handle(rt, call);
    const confidence = try confidence_option(rt, node_shared.state_of(call), argument(call, 1));
    const result = try call_handle(rt, handle, "welchTest", &.{ other, confidence });
    if (result == undefined_value) return undefined_value;
    const made = try null_object_from(rt, result, &.{ "tStatistic", "degreesOfFreedom", "pValue" });
    const interval = object.create_object(rt, null_value);
    try object.create_data_property_or_throw(rt, interval, define.key_of(rt, "lower"), try object.get_property(rt, result, object.key_from_number(rt, 3)));
    try object.create_data_property_or_throw(rt, interval, define.key_of(rt, "upper"), try object.get_property(rt, result, object.key_from_number(rt, 4)));
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "confidenceInterval"), interval);
    return made;
}

//
// mannWhitneyTest(other).
//
fn mann_whitney_test_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const other = try other_handle(rt, call);
    const result = try call_handle(rt, handle, "mannWhitneyTest", &.{other});
    if (result == undefined_value) return undefined_value;
    return null_object_from(rt, result, &.{ "uStatistic", "zScore", "pValue" });
}

//
// cohensD(other).
//
fn cohens_d_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const other = try other_handle(rt, call);
    return call_handle(rt, handle, "cohensD", &.{other});
}

//
// cliffsD(other).
//
fn cliffs_d_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const other = try other_handle(rt, call);
    return call_handle(rt, handle, "cliffsD", &.{other});
}

//
// A new Map, `new Map()`.
//
fn new_map(rt: *Runtime) Thrown!Value {
    return node_shared.make_map(rt);
}

//
// linearBuckets(stepSize).
//
fn linear_buckets_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const step_size = argument(call, 0);
    try validate(rt, "validateInteger", &.{ step_size, text(rt, "stepSize"), number(1) });
    const map = try new_map(rt);
    _ = try call_handle(rt, handle, "linearBuckets", &.{ step_size, map });
    return map;
}

//
// logBuckets(firstBucket, base).
//
fn log_buckets_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const first_bucket = argument(call, 0);
    const base = argument(call, 1);
    try validate(rt, "validateInteger", &.{ first_bucket, text(rt, "firstBucket"), number(1) });
    try validate(rt, "validateNumber", &.{ base, text(rt, "base") });
    if (value_module.to_number_unchecked(base) <= 1) {
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "base"), text(rt, "> 1"), base });
    }
    const map = try new_map(rt);
    _ = try call_handle(rt, handle, "logBuckets", &.{ first_bucket, base, map });
    return map;
}

//
// validateNumber(percentile, 'percentile') and its range check.
//
fn check_percentile(rt: *Runtime, value: Value) Thrown!void {
    try validate(rt, "validateNumber", &.{ value, text(rt, "percentile") });
    const p = value_module.to_number_unchecked(value);
    if (std.math.isNan(p) or p <= 0 or p > 100) {
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "percentile"), text(rt, "> 0 && <= 100"), value });
    }
}

//
// percentile(percentile).
//
fn percentile_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    try check_percentile(rt, argument(call, 0));
    return call_handle(rt, handle, "percentile", &.{argument(call, 0)});
}

//
// percentileBigInt(percentile).
//
fn percentile_big_int_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    try check_percentile(rt, argument(call, 0));
    return call_handle(rt, handle, "percentileBigInt", &.{argument(call, 0)});
}

//
// percentileCI(percentile, options = kEmptyObject).
//
fn percentile_ci_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    try check_percentile(rt, argument(call, 0));
    const confidence = try confidence_option(rt, node_shared.state_of(call), argument(call, 1));
    const result = try call_handle(rt, handle, "percentileCI", &.{ argument(call, 0), confidence });
    if (result == undefined_value) return undefined_value;
    return null_object_from(rt, result, &.{ "value", "lower", "upper" });
}

//
// get percentiles().
//
fn get_percentiles(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const map = try new_map(rt);
    _ = try call_handle(rt, handle, "percentiles", &.{map});
    return map;
}

//
// get percentilesBigInt().
//
fn get_percentiles_big_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const map = try new_map(rt);
    _ = try call_handle(rt, handle, "percentilesBigInt", &.{map});
    return map;
}

//
// The comparator `(a, b) => a - b`.
//
fn subtract_comparator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return operators.numeric(rt, .subtract, argument(call, 0), argument(call, 1));
}

//
// `[...value]`: the values the array's iterator gives, in a new array.
//
fn spread(rt: *Runtime, value: Value) Thrown!Value {
    const made = node_shared.make_array(rt);
    const record = try iteration.get_iterator(rt, value, false);
    while (true) {
        const next = try iteration.step(rt, record);
        if (next == value_module.empty_value) break;
        _ = try node_shared.array_push(rt, made, next);
    }
    return made;
}

//
// `new Float64Array(list)` of a sorted array of numbers.
//
fn float64_array_of(rt: *Runtime, list: Value) Thrown!Value {
    const constructor = try node_shared.property(rt, runtime_state.intrinsic(rt, .float64_array_prototype), "constructor");
    return function.construct(rt, constructor, &.{list}, constructor);
}

//
// percentilesAt(percentiles).
//
fn percentiles_at_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    const percentiles = argument(call, 0);
    try validate(rt, "validateArray", &.{ percentiles, text(rt, "percentiles") });
    var i: u64 = 0;
    while (i < try node_shared.array_length(rt, percentiles)) : (i += 1) {
        const item = try node_shared.array_at(rt, percentiles, i);
        const label = try element_label(rt, "percentiles", i);
        try validate(rt, "validateNumber", &.{ item, label });
        const p = value_module.to_number_unchecked(item);
        if (std.math.isNan(p) or p <= 0 or p > 100) {
            return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ label, text(rt, "> 0 && <= 100"), item });
        }
    }
    const sorted = try spread(rt, percentiles);
    const comparator = define.create_function(rt, subtract_comparator, node_shared.text_value(rt, ""), 2);
    _ = try node_shared.call_method(rt, sorted, "sort", &.{comparator});
    const input = try float64_array_of(rt, sorted);
    const map = try new_map(rt);
    _ = try call_handle(rt, handle, "percentilesAt", &.{ map, input });
    return map;
}

//
// The text `${base}[${i}]`.
//
fn element_label(rt: *Runtime, base: []const u8, index: u64) Thrown!Value {
    var buffer: [64]u8 = undefined;
    const label = std.fmt.bufPrint(&buffer, "{s}[{d}]", .{ base, index }) catch unreachable;
    return text(rt, label);
}

//
// The text `options.probabilities[${i}]`.
//
fn probability_label(rt: *Runtime, index: u64) Thrown!Value {
    return element_label(rt, "options.probabilities", index);
}

//
// qrde(options = kEmptyObject).
//
fn qrde_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try histogram_handle(rt, call);
    var options = argument(call, 0);
    if (options == undefined_value) options = try node_shared.state_get(rt, node_shared.state_of(call), "kEmptyObject");
    try validate(rt, "validateObject", &.{ options, text(rt, "options") });
    const bins = try object.get_property(rt, options, define.key_of(rt, "bins"));
    const probabilities = try object.get_property(rt, options, define.key_of(rt, "probabilities"));
    var dequantize = try object.get_property(rt, options, define.key_of(rt, "dequantize"));
    if (dequantize == undefined_value) dequantize = text(rt, "hdr");
    var cache = try object.get_property(rt, options, define.key_of(rt, "cache"));
    if (cache == undefined_value) cache = value_module.false_value;
    if (bins != undefined_value and probabilities != undefined_value) {
        return throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options"), options, text(rt, "\"bins\" and \"probabilities\" are mutually exclusive") });
    }
    var boundaries: Value = undefined;
    if (probabilities == undefined_value) {
        const bin_count = if (value_module.is_nullish(bins)) number(100) else bins;
        try validate(rt, "validateInteger", &.{ bin_count, text(rt, "options.bins"), number(1), number(1000) });
        const count_value = value_module.to_number_unchecked(bin_count);
        const length: usize = @intFromFloat(count_value + 1);
        const gpa = runtime_state.system_allocator(rt);
        const values = gpa.alloc(f64, length) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        defer gpa.free(values);
        for (values, 0..) |*slot, i| slot.* = @as(f64, @floatFromInt(i)) / count_value;
        boundaries = try to_float64_array(rt, values);
    } else {
        try validate(rt, "validateArray", &.{ probabilities, text(rt, "options.probabilities"), number(2) });
        const length = try node_shared.array_length(rt, probabilities);
        if (length > 1001) {
            return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.probabilities.length"), text(rt, ">= 2 && <= 1001"), number(@floatFromInt(length)) });
        }
        const gpa = runtime_state.system_allocator(rt);
        const values = gpa.alloc(f64, @intCast(length)) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        defer gpa.free(values);
        var previous: f64 = -1;
        for (values, 0..) |*slot, i| {
            const probability = try node_shared.array_at(rt, probabilities, i);
            try validate(rt, "validateNumber", &.{ probability, try probability_label(rt, i), number(0), number(1) });
            const p = value_module.to_number_unchecked(probability);
            if (p <= previous) {
                return throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options.probabilities"), probabilities, text(rt, "must be strictly increasing") });
            }
            slot.* = p;
            previous = p;
        }
        if (values[0] != 0 or values[values.len - 1] != 1) {
            return throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options.probabilities"), probabilities, text(rt, "must start with 0 and end with 1") });
        }
        boundaries = try to_float64_array(rt, values);
    }
    const modes = node_shared.make_array(rt);
    for ([_][]const u8{ "none", "hdr", "all" }) |mode| _ = try node_shared.array_push(rt, modes, text(rt, mode));
    try validate(rt, "validateOneOf", &.{ dequantize, text(rt, "options.dequantize"), modes });
    try validate(rt, "validateBoolean", &.{ cache, text(rt, "options.cache") });
    var mode: f64 = 0;
    if (string.equals_latin1(rt, dequantize, "hdr")) {
        mode = 1;
    } else if (string.equals_latin1(rt, dequantize, "all")) {
        mode = 2;
    }
    return call_handle(rt, handle, "qrde", &.{ boundaries, number(mode), cache });
}

//
// snapshot(): `new ClonedHistogram(this[kHandle].snapshot())`.
//
fn snapshot_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = try histogram_handle(rt, call);
    const taken = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "snapshot", &.{});
    const cloned = try node_shared.state_get(rt, state, "ClonedHistogram");
    return function.construct(rt, cloned, &.{taken}, cloned);
}

//
// diff(other): `new ClonedHistogram(this[kHandle].diff(other[kHandle]))`.
//
fn diff_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = try histogram_handle(rt, call);
    const other = try other_handle(rt, call);
    const made = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "diff", &.{other});
    const cloned = try node_shared.state_get(rt, state, "ClonedHistogram");
    return function.construct(rt, cloned, &.{made}, cloned);
}

//
// [kClone]() of Histogram and RecordableHistogram: the handle and the class to deserialize as.
//
fn clone_with(rt: *Runtime, call: *const NativeCall, info: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = try get_symbol(rt, state, call.this, "kHandle");
    const data = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, data, define.key_of(rt, "handle"), handle);
    const made = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "data"), data);
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "deserializeInfo"), text(rt, info));
    return made;
}

//
// [kClone]() of Histogram.
//
fn histogram_clone(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return clone_with(rt, call, "internal/histogram:ClonedHistogram");
}

//
// [kClone]() of RecordableHistogram.
//
fn recordable_clone(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return clone_with(rt, call, "internal/histogram:ClonedRecordableHistogram");
}

//
// [kDeserialize]({ handle }): `this[kHandle] = handle;`.
//
fn histogram_deserialize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = argument(call, 0);
    if (value_module.is_nullish(data)) {
        return get_symbol(rt, state, data, "kHandle");
    }
    const handle = try node_shared.property(rt, try conversions.to_object(rt, data), "handle");
    try set_symbol(rt, state, call.this, "kHandle", handle);
    return undefined_value;
}

//
// toJSON().
//
fn to_json_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const names = [_][]const u8{ "count", "min", "max", "mean", "exceeds", "stddev", "skewness", "kurtosis", "ewmaMean", "ewmaStddev", "ewmaErrorRate" };
    const target = try conversions.to_object(rt, call.this);
    const json = object.create_plain_object(rt);
    for (names) |name| {
        try object.create_data_property_or_throw(rt, json, define.key_of(rt, name), try node_shared.property(rt, target, name));
    }
    const map = try node_shared.property(rt, target, "percentiles");
    // ObjectFromEntries(MapPrototypeEntries(this.percentiles)).
    const map_prototype = runtime_state.intrinsic(rt, .map_prototype);
    const entries_function = try object.get_property(rt, map_prototype, define.key_of(rt, "entries"));
    const entries = try function.call(rt, entries_function, map, &.{});
    const object_constructor = try node_shared.property(rt, runtime_state.intrinsic(rt, .object_prototype), "constructor");
    const from_entries = try node_shared.property(rt, object_constructor, "fromEntries");
    const percentiles = try function.call(rt, from_entries, object_constructor, &.{entries});
    try object.create_data_property_or_throw(rt, json, define.key_of(rt, "percentiles"), percentiles);
    return json;
}

//
// class RecordableHistogram extends Histogram.
//
pub fn create_recordable_class(rt: *Runtime, state: Value, histogram_class: Value) Thrown!Value {
    const parent_prototype = try node_shared.property(rt, histogram_class, "prototype");
    const prototype = object.create_object(rt, parent_prototype);
    const constructor = node_shared.create_class(rt, recordable_constructor, "RecordableHistogram", 0, prototype, histogram_class, state);
    node_shared.define_kept_method(rt, prototype, "record", record_method, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "recordDelta", record_delta_method, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "recordCorrected", record_corrected_method, 2, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "subtract", subtract_method, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "add", add_method, 1, state, false, @src());
    try define_symbol_method(rt, state, prototype, "kClone", recordable_clone, "[messaging_clone_symbol]", 0);
    try define_symbol_method(rt, state, prototype, "kDeserialize", histogram_deserialize, "[messaging_deserialize_symbol]", 1);
    return constructor;
}

//
// constructor(skipThrowSymbol = undefined) of RecordableHistogram: its check, then
// `super(skipThrowSymbol)`.
//
pub fn recordable_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "RecordableHistogram");
    const state = node_shared.state_of(call);
    const skip = argument(call, 0);
    if (skip != try node_shared.state_get(rt, state, "kSkipThrow")) {
        return throw_code(rt, "ERR_ILLEGAL_CONSTRUCTOR", &.{});
    }
    const histogram_class = try node_shared.state_get(rt, state, "Histogram");
    return function.construct(rt, histogram_class, &.{skip}, call.new_target);
}

//
// `if (this[kRecordable] === undefined) throw new ERR_INVALID_THIS('RecordableHistogram');`
// and `this[kHandle]`.
//
fn recordable_handle(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (try get_symbol(rt, state, call.this, "kRecordable") == undefined_value) {
        return throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, "RecordableHistogram")});
    }
    return get_symbol(rt, state, call.this, "kHandle");
}

//
// record(val).
//
fn record_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try recordable_handle(rt, call);
    const val = argument(call, 0);
    if (value_module.is_bigint(val)) {
        _ = try call_handle(rt, handle, "record", &.{val});
        return undefined_value;
    }
    try validate(rt, "validateInteger", &.{ val, text(rt, "val"), number(0) });
    _ = try call_handle(rt, handle, "record", &.{val});
    return undefined_value;
}

//
// recordDelta().
//
fn record_delta_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try recordable_handle(rt, call);
    _ = try call_handle(rt, handle, "recordDelta", &.{});
    return undefined_value;
}

//
// recordCorrected(val, expectedInterval).
//
fn record_corrected_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try recordable_handle(rt, call);
    const val = argument(call, 0);
    const expected_interval = argument(call, 1);
    if (value_module.is_bigint(val)) {
        if (!value_module.is_bigint(expected_interval)) {
            return throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "expectedInterval"), text(rt, "bigint"), expected_interval });
        }
        _ = try call_handle(rt, handle, "recordCorrected", &.{ val, expected_interval });
        return undefined_value;
    }
    try validate(rt, "validateInteger", &.{ val, text(rt, "val"), number(0) });
    try validate(rt, "validateInteger", &.{ expected_interval, text(rt, "expectedInterval"), number(1) });
    _ = try call_handle(rt, handle, "recordCorrected", &.{ val, expected_interval });
    return undefined_value;
}

//
// `if (other[kRecordable] === undefined) throw new ERR_INVALID_ARG_TYPE('other',
// 'RecordableHistogram', other);` and `other[kHandle]`.
//
fn recordable_other(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const other = argument(call, 0);
    if (try get_symbol(rt, state, other, "kRecordable") == undefined_value) {
        return throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "other"), text(rt, "RecordableHistogram"), other });
    }
    return get_symbol(rt, state, other, "kHandle");
}

//
// subtract(other).
//
fn subtract_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try recordable_handle(rt, call);
    const other = try recordable_other(rt, call);
    _ = try call_handle(rt, handle, "subtract", &.{other});
    return undefined_value;
}

//
// add(other).
//
fn add_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try recordable_handle(rt, call);
    const other = try recordable_other(rt, call);
    _ = try call_handle(rt, handle, "add", &.{other});
    return undefined_value;
}

//
// class SlidingWindowHistogram.
//
pub fn create_sliding_class(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(rt, sliding_constructor, "SlidingWindowHistogram", 0, prototype, 0, state);
    node_shared.define_kept_method(rt, prototype, "record", sliding_record_method, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "snapshot", sliding_snapshot_method, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "reset", sliding_reset_method, 0, state, false, @src());
    return constructor;
}

//
// constructor(skipThrowSymbol = undefined) of SlidingWindowHistogram.
//
pub fn sliding_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "SlidingWindowHistogram");
    const state = node_shared.state_of(call);
    if (argument(call, 0) != try node_shared.state_get(rt, state, "kSkipThrow")) {
        return throw_code(rt, "ERR_ILLEGAL_CONSTRUCTOR", &.{});
    }
    const sliding_class = try node_shared.state_get(rt, state, "SlidingWindowHistogram");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, sliding_class, "prototype"));
    return object.create_object(rt, prototype);
}

//
// `if (this[kSlidingWindowHandle] === undefined) throw new
// ERR_INVALID_THIS('SlidingWindowHistogram');` and the handle.
//
fn sliding_handle(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = try get_symbol(rt, state, call.this, "kSlidingWindowHandle");
    if (handle == undefined_value) {
        return throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, "SlidingWindowHistogram")});
    }
    return handle;
}

//
// record(val) of SlidingWindowHistogram.
//
fn sliding_record_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try sliding_handle(rt, call);
    const val = argument(call, 0);
    if (value_module.is_bigint(val)) {
        _ = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "record", &.{val});
        return undefined_value;
    }
    try validate(rt, "validateInteger", &.{ val, text(rt, "val"), number(0) });
    _ = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "record", &.{val});
    return undefined_value;
}

//
// snapshot() of SlidingWindowHistogram.
//
fn sliding_snapshot_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = try sliding_handle(rt, call);
    const taken = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "snapshot", &.{});
    const cloned = try node_shared.state_get(rt, state, "ClonedHistogram");
    return function.construct(rt, cloned, &.{taken}, cloned);
}

//
// reset() of SlidingWindowHistogram.
//
fn sliding_reset_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try sliding_handle(rt, call);
    _ = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "reset", &.{});
    return undefined_value;
}

//
// function ClonedHistogram(handle): a Histogram holding `handle`. markTransferMode is not
// translated yet (see the header).
//
pub fn cloned_histogram(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const histogram_class = try node_shared.state_get(rt, state, "Histogram");
    const histogram = try function.construct(rt, histogram_class, &.{try node_shared.state_get(rt, state, "kSkipThrow")}, histogram_class);
    try set_symbol(rt, state, histogram, "kHandle", argument(call, 0));
    return histogram;
}

//
// function ClonedRecordableHistogram(handle): a RecordableHistogram holding `handle`, with
// kRecordable set and its own constructor property.
//
pub fn cloned_recordable_histogram(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const recordable_class = try node_shared.state_get(rt, state, "RecordableHistogram");
    const histogram = try function.construct(rt, recordable_class, &.{try node_shared.state_get(rt, state, "kSkipThrow")}, recordable_class);
    try set_symbol(rt, state, histogram, "kRecordable", value_module.true_value);
    try set_symbol(rt, state, histogram, "kHandle", argument(call, 0));
    _ = try object.set(rt, histogram, runtime_state.name_value(rt, .constructor), recordable_class, histogram);
    return histogram;
}

//
// createRecordableHistogram(handle): `new ClonedRecordableHistogram(handle)`.
//
pub fn create_recordable_histogram(rt: *Runtime, state: Value, handle: Value) Thrown!Value {
    const cloned = try node_shared.state_get(rt, state, "ClonedRecordableHistogram");
    return function.construct(rt, cloned, &.{handle}, cloned);
}

//
// Reads a lowest or highest option as a BigInt would, `BigInt(value)` of a validated value.
//
fn as_i128(given: Value) i128 {
    if (value_module.is_bigint(given)) {
        return bigint.const_of(given).toInt(i128) catch unreachable;
    }
    return @intFromFloat(value_module.to_number_unchecked(given));
}

//
// validateHistogramOptions(lowest, highest, figures).
//
pub fn validate_histogram_options(rt: *Runtime, lowest: Value, highest: Value, figures: Value) Thrown!void {
    const max_int64 = std.math.maxInt(i64);
    const max_safe = number(9007199254740991);
    if (!value_module.is_bigint(lowest)) {
        try validate(rt, "validateInteger", &.{ lowest, text(rt, "options.lowest"), number(1), max_safe });
    } else {
        const value = bigint.const_of(lowest).toInt(i128) catch std.math.maxInt(i128);
        if (value < 1 or value > max_int64) {
            return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.lowest"), text(rt, ">= 1n && <= 9223372036854775807n"), lowest });
        }
    }
    if (!value_module.is_bigint(highest)) {
        try validate(rt, "validateInteger", &.{ highest, text(rt, "options.highest"), number(1), max_safe });
    } else {
        const value = bigint.const_of(highest).toInt(i128) catch std.math.maxInt(i128);
        if (value < 1 or value > max_int64) {
            return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.highest"), text(rt, ">= 1n && <= 9223372036854775807n"), highest });
        }
    }
    const minimum_highest: i128 = 2 * as_i128(lowest);
    if (as_i128(highest) < minimum_highest) {
        var buffer: [80]u8 = undefined;
        const range = std.fmt.bufPrint(&buffer, ">= 2 * options.lowest ({d}n)", .{minimum_highest}) catch unreachable;
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.highest"), text(rt, range), highest });
    }
    try validate(rt, "validateInteger", &.{ figures, text(rt, "options.figures"), number(1), number(5) });
}

//
// The validateHistogramOptions function.
//
fn validate_histogram_options_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try validate_histogram_options(rt, argument(call, 0), argument(call, 1), argument(call, 2));
    return undefined_value;
}

//
// `const { name = fallback } = options;`.
//
fn option_or(rt: *Runtime, options: Value, name: []const u8, fallback: Value) Thrown!Value {
    const given = try object.get_property(rt, try conversions.to_object(rt, options), define.key_of(rt, name));
    return if (given == undefined_value) fallback else given;
}

//
// createHistogram(options = kEmptyObject).
//
fn create_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) options = try node_shared.state_get(rt, node_shared.state_of(call), "kEmptyObject");
    try validate(rt, "validateObject", &.{ options, text(rt, "options") });
    const lowest = try option_or(rt, options, "lowest", number(1));
    const highest = try option_or(rt, options, "highest", number(9007199254740991));
    const figures = try option_or(rt, options, "figures", number(3));
    const half_life = try option_or(rt, options, "halfLife", number(0));
    const threshold = try option_or(rt, options, "threshold", number(0));
    try validate_histogram_options(rt, lowest, highest, figures);
    try validate(rt, "validateNumber", &.{ half_life, text(rt, "options.halfLife") });
    if (value_module.to_number_unchecked(half_life) < 0) {
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.halfLife"), text(rt, ">= 0"), half_life });
    }
    try validate(rt, "validateNumber", &.{ threshold, text(rt, "options.threshold") });
    if (value_module.to_number_unchecked(threshold) < 0) {
        return throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, "options.threshold"), text(rt, ">= 0"), threshold });
    }
    const base = try node_shared.state_get(rt, state, "binding.Histogram");
    const handle = try function.construct(rt, base, &.{ lowest, highest, figures, half_life, threshold }, base);
    return create_recordable_histogram(rt, state, handle);
}

//
// createSlidingWindowHistogram(options).
//
fn create_sliding_window_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    try validate(rt, "validateObject", &.{ options, text(rt, "options") });
    const chunks = try option_or(rt, options, "chunks", undefined_value);
    const chunk_duration = try option_or(rt, options, "chunkDuration", undefined_value);
    const records_per_chunk = try option_or(rt, options, "recordsPerChunk", undefined_value);
    const lowest = try option_or(rt, options, "lowest", number(1));
    const highest = try option_or(rt, options, "highest", number(9007199254740991));
    const figures = try option_or(rt, options, "figures", number(3));
    try validate(rt, "validateInteger", &.{ chunks, text(rt, "options.chunks"), number(1), number(1024) });
    try validate_histogram_options(rt, lowest, highest, figures);
    const time_based = chunk_duration != undefined_value;
    if (time_based == (records_per_chunk != undefined_value)) {
        return throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options"), options, text(rt, "must specify exactly one of \"chunkDuration\" or \"recordsPerChunk\"") });
    }
    var rotate_at: Value = undefined;
    if (time_based) {
        try validate(rt, "validateInteger", &.{ chunk_duration, text(rt, "options.chunkDuration"), number(1), number(18446744073709) });
        const nanoseconds: i64 = @as(i64, @intFromFloat(value_module.to_number_unchecked(chunk_duration))) * 1_000_000;
        rotate_at = bigint.from_integer(rt, nanoseconds);
    } else {
        try validate(rt, "validateInteger", &.{ records_per_chunk, text(rt, "options.recordsPerChunk"), number(1), number(9007199254740991) });
        rotate_at = bigint.from_integer(rt, @intFromFloat(value_module.to_number_unchecked(records_per_chunk)));
    }
    const sliding_class = try node_shared.state_get(rt, state, "SlidingWindowHistogram");
    const histogram = try function.construct(rt, sliding_class, &.{try node_shared.state_get(rt, state, "kSkipThrow")}, sliding_class);
    const binding = try node_shared.state_get(rt, state, "binding.SlidingWindowHistogram");
    const handle = try function.construct(rt, binding, &.{ lowest, highest, figures, chunks, value_module.from_boolean(time_based), rotate_at }, binding);
    try set_symbol(rt, state, histogram, "kSlidingWindowHandle", handle);
    return histogram;
}

//
// importHistogram(data).
//
fn import_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = argument(call, 0);
    if (!is_uint8_array(data)) {
        return throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "data"), text(rt, "Uint8Array"), data });
    }
    const base = try node_shared.state_get(rt, state, "binding.Histogram");
    const import_function = try node_shared.property(rt, base, "import");
    const handle = try function.call(rt, import_function, base, &.{data});
    return create_recordable_histogram(rt, state, handle);
}

test {
    _ = @import("node-histogram.test.zig");
}
