//
// Tests lower-module.zig: lowers small modules and checks the module records (imports, exports,
// requests, cells), the instantiate and body functions and that no allocation failure leaks.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");
const fixture = @import("lower-fixture.test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const LoweredModule = lower_module.LoweredModule;
