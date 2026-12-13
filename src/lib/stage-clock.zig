//
// Times the stages of a compile for jsn's --timings option. The clock starts when the compile
// starts, and each stage is marked done as it ends, so a stage's time runs from the end of the
// stage before it to its own end and the times add up to the whole compile. The compiler marks
// the stages it runs and main.zig marks the rest, then prints every time on standard error.
//

const std = @import("std");
const target_module = @import("target.zig");

const assert = std.debug.assert;

//
// The stages of a compile, in the order they run.
//
pub const Stage = enum {
    //
    // Loading and parsing every file, then putting the modules in load order.
    //
    load,

    //
    // Resolving every call to the function it calls.
    //
    resolve,

    //
    // Working out where each function and string goes in the executable.
    //
    layout,

    //
    // Writing the code, the strings and the headers of the executable into memory.
    //
    generate,

    //
    // Freeing the modules and stopping the workers, which free their own memory.
    //
    free,

    //
    // Writing the executable to its file.
    //
    write,
};

//
// How many stages a compile has.
//
pub const stage_count: u32 = @typeInfo(Stage).@"enum".fields.len;

//
// The time of each stage of one compile, and when the last stage ended.
//
pub const StageClock = struct {
    //
    // The Io the clock reads the time with.
    //
    io: std.Io,

    //
    // When the last stage was marked done, or when the clock started if no stage has been.
    //
    last_mark: std.Io.Timestamp,

    //
    // The time of each stage in nanoseconds, indexed by Stage.
    //
    stage_nanoseconds: [stage_count]u64,
};

//
// Starts `clock` now, with every stage at zero, so the first stage's time runs from this moment.
//
pub fn init_stage_clock(clock: *StageClock, io: std.Io) void {
    clock.* = .{
        .io = io,
        .last_mark = std.Io.Clock.awake.now(io),
        .stage_nanoseconds = @splat(0),
    };
}

//
// Marks `stage` done now: adds the time since the last mark to the stage and starts the next
// stage's time from this moment. Does nothing when `clock` is null, so the compiler can mark its
// stages whether or not the person asked for timings.
//
pub fn mark_stage_done(clock: ?*StageClock, stage: Stage) void {
    const stage_clock = clock orelse {
        return;
    };
    const now = std.Io.Clock.awake.now(stage_clock.io);
    const nanoseconds = stage_clock.last_mark.durationTo(now).nanoseconds;

    //
    // The awake clock never goes backwards, but the time is clamped so a clock that does cannot
    // make a stage's time negative.
    //
    const elapsed: u64 = @intCast(std.math.clamp(nanoseconds, 0, std.math.maxInt(u64)));
    stage_clock.stage_nanoseconds[@intFromEnum(stage)] += elapsed;
    stage_clock.last_mark = now;
    assert(stage_clock.last_mark.nanoseconds == now.nanoseconds);
}

//
// Writes the time of each stage in seconds to `writer`: a first line naming `target`, the platform
// the compile was for, then one line each in the order the stages run, then the total, such as
// `generate 0.0812`, so a person or a script can read them.
//
pub fn write_stage_timings(
    clock: *const StageClock,
    target: target_module.Target,
    writer: *std.Io.Writer,
) std.Io.Writer.Error!void {
    try writer.print("Timings in seconds, compiling for {s}:\n", .{
        target_module.target_name(target),
    });
    var total_nanoseconds: u64 = 0;
    for (clock.stage_nanoseconds, 0..) |nanoseconds, index| {
        const stage: Stage = @enumFromInt(index);
        try __write_stage_timings_line(writer, @tagName(stage), nanoseconds);
        total_nanoseconds += nanoseconds;
    }
    try __write_stage_timings_line(writer, "total", total_nanoseconds);
}

//
// Writes one line of write_stage_timings: the name, a space and the time in seconds with four
// decimals.
//
pub fn __write_stage_timings_line(
    writer: *std.Io.Writer,
    name: []const u8,
    nanoseconds: u64,
) std.Io.Writer.Error!void {
    assert(name.len > 0);

    const seconds = @as(f64, @floatFromInt(nanoseconds)) / std.time.ns_per_s;
    try writer.print("{s} {d:.4}\n", .{
        name,
        seconds,
    });
}

test {
    _ = @import("stage-clock.test.zig");
}
