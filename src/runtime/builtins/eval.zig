//
// Built-in area: eval. Its worker fills it in; install puts it on the realm.
//

const std = @import("std");
const runtime_state = @import("../runtime-state.zig");

const Runtime = runtime_state.Runtime;

//
// Installs this area's built-ins on the realm.
//
pub fn install(rt: *Runtime) void {
    _ = rt;
}

test {
    _ = @import("eval.test.zig");
}
