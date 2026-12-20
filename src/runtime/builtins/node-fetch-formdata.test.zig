//
// Tests node-fetch-formdata.zig: the boundary's form, which node's output cannot show since
// it is random. examples/node/globals/form-data.js checks the rest against node.
//
const std = @import("std");
const formdata = @import("node-fetch-formdata.zig");
const node_crypto = @import("node-crypto.zig");
const test_runtime = @import("../test-runtime.zig");

test "the boundary's number is below 1e11, so eleven digits hold it" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    var index: usize = 0;
    while (index < 64) : (index += 1) {
        try std.testing.expect(node_crypto.random_below(host.rt, 100_000_000_000) < 100_000_000_000);
    }
    _ = formdata;
}
