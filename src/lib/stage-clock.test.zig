//
// Tests the stage clock: starting it, marking stages done and writing the times.
//

const std = @import("std");
const stage_clock_module = @import("stage-clock.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const StageClock = stage_clock_module.StageClock;

test "init_stage_clock starts every stage at zero" {
    var clock: StageClock = undefined;
    const before = std.Io.Clock.awake.now(std.testing.io);
    stage_clock_module.init_stage_clock(&clock, std.testing.io);
    const after = std.Io.Clock.awake.now(std.testing.io);

    for (clock.stage_nanoseconds) |nanoseconds| {
        try expectEqual(@as(u64, 0), nanoseconds);
    }
    try expect(clock.last_mark.nanoseconds >= before.nanoseconds);
    try expect(clock.last_mark.nanoseconds <= after.nanoseconds);
}

test "mark_stage_done adds the time since the last mark to the stage" {
    var clock: StageClock = undefined;
    stage_clock_module.init_stage_clock(&clock, std.testing.io);

    //
    // Moving the last mark back a second makes the first stage at least a second long, whatever
    // the machine's speed.
    //
    clock.last_mark.nanoseconds -= std.time.ns_per_s;
    stage_clock_module.mark_stage_done(&clock, .load);
    const load_nanoseconds = clock.stage_nanoseconds[@intFromEnum(stage_clock_module.Stage.load)];
    try expect(load_nanoseconds >= std.time.ns_per_s);

    const first_mark = clock.last_mark;
    stage_clock_module.mark_stage_done(&clock, .resolve);
    try expect(clock.last_mark.nanoseconds >= first_mark.nanoseconds);
    try expect(clock.stage_nanoseconds[@intFromEnum(stage_clock_module.Stage.resolve)] <
        std.time.ns_per_s);

    //
    // Marking a stage again adds to its time.
    //
    clock.last_mark.nanoseconds -= std.time.ns_per_s;
    stage_clock_module.mark_stage_done(&clock, .load);
    try expect(clock.stage_nanoseconds[@intFromEnum(stage_clock_module.Stage.load)] >=
        load_nanoseconds + std.time.ns_per_s);
    try expectEqual(@as(u64, 0), clock.stage_nanoseconds[@intFromEnum(
        stage_clock_module.Stage.write,
    )]);
}

test "mark_stage_done clamps a clock that went backwards to zero" {
    var clock: StageClock = undefined;
    stage_clock_module.init_stage_clock(&clock, std.testing.io);
    clock.last_mark.nanoseconds += 1000 * std.time.ns_per_s;
    stage_clock_module.mark_stage_done(&clock, .generate);
    try expectEqual(@as(u64, 0), clock.stage_nanoseconds[@intFromEnum(
        stage_clock_module.Stage.generate,
    )]);
}

test "mark_stage_done does nothing without a clock" {
    stage_clock_module.mark_stage_done(null, .load);
}

test "write_stage_timings writes each stage and the total in seconds" {
    var clock: StageClock = undefined;
    stage_clock_module.init_stage_clock(&clock, std.testing.io);
    clock.stage_nanoseconds = .{
        212_300_000,
        10_100_000,
        15_200_000,
        80_400_000,
        5_000_000,
        30_100_000,
    };

    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try stage_clock_module.write_stage_timings(&clock, .aarch64_windows, &writer);
    try expectEqualStrings(
        "Timings in seconds, compiling for aarch64-windows:\n" ++
            "load 0.2123\n" ++
            "resolve 0.0101\n" ++
            "layout 0.0152\n" ++
            "generate 0.0804\n" ++
            "free 0.0050\n" ++
            "write 0.0301\n" ++
            "total 0.3531\n",
        writer.buffered(),
    );
}

test "write_stage_timings reports a writer that fails" {
    var clock: StageClock = undefined;
    stage_clock_module.init_stage_clock(&clock, std.testing.io);

    //
    // Each size cuts the output off at a different line, so every write in the function fails
    // once.
    //
    const lengths = [_]usize{ 0, 55, 70, 85, 100, 115, 125, 140 };
    for (lengths) |length| {
        var buffer: [256]u8 = undefined;
        var writer: std.Io.Writer = .fixed(buffer[0..length]);
        try std.testing.expectError(
            error.WriteFailed,
            stage_clock_module.write_stage_timings(&clock, .x86_64_linux, &writer),
        );
    }
}

test "__write_stage_timings_line writes the name and the seconds" {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try stage_clock_module.__write_stage_timings_line(&writer, "layout", 1_500_000_000);
    try expectEqualStrings("layout 1.5000\n", writer.buffered());
}
