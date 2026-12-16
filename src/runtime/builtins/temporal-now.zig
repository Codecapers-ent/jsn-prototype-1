//
// Built-in area: Temporal.Now (ECMA-262 Temporal, 2). The current exact time and the host's
// time zone. docs/temporal.md describes it.
//

const define = @import("define.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_instant = @import("temporal-instant.zig");
const time_zone = @import("temporal-time-zone.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

pub fn install(rt: *Runtime) Value {
    const now = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    _ = define.define_method(rt, now, "instant", instant, 0);
    _ = define.define_method(rt, now, "timeZoneId", time_zone_id, 0);
    define.define_string_tag(rt, now, "Temporal.Now");
    return now;
}

//
// Temporal.Now.instant(): the current time as an Instant.
//
fn instant(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return temporal_instant.now(rt);
}

//
// Temporal.Now.timeZoneId(): the host's time zone identifier.
//
fn time_zone_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return time_zone.id_value(rt, time_zone.system(rt));
}

test {
    _ = @import("temporal-now.test.zig");
}
