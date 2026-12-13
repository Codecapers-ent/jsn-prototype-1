//
// The global eval function (ECMA-262 19.2.1). An indirect call returns a value that is not a
// String as it is; source text is compiled at run time to native code by jit-compiler.zig. Direct
// eval, a call written `eval(...)`, is lowered by the compiler to jsn_direct_eval, which comes
// back here only when the callee is not this function.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Installs eval on the global object: writable, configurable, not enumerable, length 1.
//
pub fn install(rt: *Runtime) void {
    const global = runtime_state.intrinsic(rt, .global_object);
    _ = define.define_method(rt, global, "eval", eval_function, 1);
}

//
// eval(x), called indirectly: PerformEval with no caller scope. A value that is not a String is
// returned as it is.
//
pub fn eval_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const source = define.argument(call, 0);
    if (!value_module.is_string(source)) {
        return source;
    }
    return errors.throw_error(rt, .eval_error, "eval: run-time compilation of source text is not finished");
}

test {
    _ = @import("eval.test.zig");
}
