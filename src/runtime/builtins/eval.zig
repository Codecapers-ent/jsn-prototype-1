//
// The global eval function (ECMA-262 19.2.1). jsn compiles programs ahead of time and does not
// support eval: a direct call written `eval(...)` is a compile-time error, and the global eval
// function, reached by an indirect call such as `(0, eval)(text)` or `globalThis.eval(text)`,
// throws an EvalError with the same message. The Function constructors are separate
// (function.zig).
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
// The message of the EvalError, the same as the compiler's error for a direct eval.
//
pub const not_supported_message = "eval is not supported: jsn compiles programs ahead of time";

//
// Installs eval on the global object: writable, configurable, not enumerable, length 1.
//
pub fn install(rt: *Runtime) void {
    const global = runtime_state.intrinsic(rt, .global_object);
    _ = define.define_method(rt, global, "eval", eval_function, 1);
}

//
// eval(x): throws an EvalError whatever the argument, because jsn has no compiler at run time.
//
pub fn eval_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_error(rt, .eval_error, not_supported_message);
}

test {
    _ = @import("eval.test.zig");
}
