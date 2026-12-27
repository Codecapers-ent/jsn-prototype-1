//
// Implements node:readline and node:readline/promises in Zig: createInterface,
// Interface, emitKeypressEvents, the cursor functions and the promises
// Interface and Readline classes, following lib/readline.js and
// lib/readline/promises.js from v26.15.0. An interface reads lines from its
// input stream, or edits a line key by key when it is a terminal interface,
// and writes its prompt and refreshes to its output stream. The module's
// dependencies are node:internal/errors, node:events, node:buffer,
// node:string_decoder and node:stream, in that order; node:readline/promises
// depends on node:readline and gives the promises object it made.
// node-modules.zig evaluates the modules by calling evaluate_readline and
// evaluate_readline_promises here. docs/node-modules.md explains how built-in
// modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_tty = @import("node-tty.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The names node:readline exports besides the default export, in the order
// the default export object holds them, which is the order evaluate_readline
// fills their cells in.
//
pub const export_names = [_][]const u8{
    "Interface",
    "clearLine",
    "clearScreenDown",
    "createInterface",
    "cursorTo",
    "emitKeypressEvents",
    "moveCursor",
    "promises",
};

//
// The names node:readline/promises exports besides the default export, in the
// order its object holds them.
//
pub const promises_export_names = [_][]const u8{
    "Interface",
    "Readline",
    "createInterface",
};

//
// One key a keypress decoder read from input text: the text it came from, the
// name node gives the key, the modifier keys held with it and the code node
// gives an escape sequence key, each as values a keypress listener receives.
// A name or code of undefined is a key node gives no name or code.
//
pub const Key = struct {
    //
    // The input text the key came from.
    //
    sequence: Value,

    //
    // The key's name, such as "up" or "a", or undefined.
    //
    name: Value,

    //
    // Whether the control key was held.
    //
    ctrl: bool,

    //
    // Whether the meta key was held.
    //
    meta: bool,

    //
    // Whether the shift key was held.
    //
    shift: bool,

    //
    // The escape sequence code, such as "[A", or undefined.
    //
    code: Value,

    //
    // The text a keypress listener receives first, or undefined for a key
    // that inserts no text.
    //
    text: Value,
};

//
// Fills node:readline's exports: the readline object as the default export
// and each of its properties as a named export with the same value. The
// module's dependencies, in the order its description in the module table
// lists them, are node:internal/errors, node:events, node:buffer,
// node:string_decoder and node:stream.
//
pub fn evaluate_readline(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "AbortError",
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_ARG_VALUE",
        "ERR_INVALID_THIS",
        "ERR_OUT_OF_RANGE",
        "validateAbortSignal",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        assert(object.is_callable(value));
        node_shared.state_set(rt, state, name, value);
    }
    const emitter = try node_modules.dependency_export(rt, index, 1, "EventEmitter");
    assert(object.is_callable(emitter));
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const buffer = try node_modules.dependency_export(rt, index, 2, "Buffer");
    assert(object.is_callable(buffer));
    node_shared.state_set(rt, state, "Buffer", buffer);
    const decoder = try node_modules.dependency_export(rt, index, 3, "StringDecoder");
    assert(object.is_callable(decoder));
    node_shared.state_set(rt, state, "StringDecoder", decoder);
    const writable = try node_modules.dependency_export(rt, index, 4, "Writable");
    assert(object.is_callable(writable));
    node_shared.state_set(rt, state, "Writable", writable);
    const holders = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "holders", holders);
    const keypress_states = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "keypressStates", keypress_states);
    const made = try create_readline_object(rt, state);
    assert(value_module.is_object(made));
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Fills node:readline/promises' exports from node:readline's promises object:
// the same Interface, Readline and createInterface, as node gives them. The
// module's one dependency is node:readline.
//
pub fn evaluate_readline_promises(rt: *Runtime, index: u64) Thrown!void {
    const promises = try node_modules.dependency_export(rt, index, 0, "promises");
    assert(value_module.is_object(promises));
    try node_modules.set_export(rt, index, "default", promises);
    for (promises_export_names) |name| {
        const value = try node_shared.property(rt, promises, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes the object node:readline gives as its default export, with its
// properties in node's order, and the promises object its promises property
// holds. The classes and functions also sit in the shared state, where the
// constructors find them.
//
pub fn create_readline_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    try create_interface_classes(rt, state);
    const made = object.create_plain_object(rt);
    const interface = try node_shared.state_get(rt, state, "Interface");
    node_shared.define_data(rt, made, "Interface", interface, attribute.default_data);
    const clear_line = make_module_function(rt, state, "clearLine", clear_line_body, 3);
    node_shared.define_data(rt, made, "clearLine", clear_line, attribute.default_data);
    const clear_down = make_module_function(
        rt,
        state,
        "clearScreenDown",
        clear_screen_down_body,
        2,
    );
    node_shared.define_data(rt, made, "clearScreenDown", clear_down, attribute.default_data);
    const create = make_module_function(rt, state, "createInterface", create_interface_body, 4);
    node_shared.define_data(rt, made, "createInterface", create, attribute.default_data);
    node_shared.state_set(rt, state, "createInterface", create);
    const cursor_to = make_module_function(rt, state, "cursorTo", cursor_to_body, 4);
    node_shared.define_data(rt, made, "cursorTo", cursor_to, attribute.default_data);
    const emit_keys = make_module_function(
        rt,
        state,
        "emitKeypressEvents",
        emit_keypress_events_body,
        1,
    );
    node_shared.define_data(rt, made, "emitKeypressEvents", emit_keys, attribute.default_data);
    const move_cursor = make_module_function(rt, state, "moveCursor", move_cursor_body, 4);
    node_shared.define_data(rt, made, "moveCursor", move_cursor, attribute.default_data);
    const promises = try create_promises_object(rt, state);
    node_shared.define_data(rt, made, "promises", promises, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the object node:readline/promises gives, with Interface, Readline and
// createInterface in node's order, and keeps it in the shared state.
//
pub fn create_promises_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const interface = try node_shared.state_get(rt, state, "PromisesInterface");
    node_shared.define_data(rt, made, "Interface", interface, attribute.default_data);
    const readline_class = try create_readline_class(rt, state);
    node_shared.state_set(rt, state, "Readline", readline_class);
    node_shared.define_data(rt, made, "Readline", readline_class, attribute.default_data);
    const create = make_module_function(
        rt,
        state,
        "createInterface",
        create_promises_interface_body,
        4,
    );
    node_shared.define_data(rt, made, "createInterface", create, attribute.default_data);
    node_shared.state_set(rt, state, "promises", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes one function of the module, a plain function holding the shared state
// in its first slot, as node's module functions are.
//
pub fn make_module_function(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    assert(object.is_callable(made));
    return made;
}

//
// Defines a method named `name` on a prototype, writable and configurable and
// enumerable only when `enumerable` is set, holding the shared state in its
// first slot. Returns the function.
//
pub fn define_interface_method(
    rt: *Runtime,
    prototype: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    enumerable: bool,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    return node_shared.define_method_on(rt, prototype, name, body, length, state, enumerable);
}

//
// Defines a legacy method named `name` on the exported Interface prototype,
// enumerable, writable and configurable as node defines its legacy methods,
// with the function name node gives it. Returns the function.
//
pub fn define_legacy_method(
    rt: *Runtime,
    prototype: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    const name_value = node_shared.text_value(rt, function_name);
    const made = define.create_function(rt, body, name_value, length);
    define.slots_of(made)[0] = state;
    node_shared.define_data(rt, prototype, name, made, attribute.default_data);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Defines a legacy accessor named `name` on the exported Interface
// prototype, neither enumerable nor configurable as node defines its legacy
// accessors, reading and writing the holder field `field_name`.
//
pub fn define_legacy_accessor(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    field_name: []const u8,
) void {
    assert(name.len > 0);
    assert(field_name.len > 0);
    const getter = make_holder_function(
        rt,
        state,
        state,
        field_name,
        legacy_getter_body,
        "get",
        0,
    );
    const setter = make_holder_function(
        rt,
        state,
        state,
        field_name,
        legacy_setter_body,
        "set",
        1,
    );
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, name),
        getter,
        setter,
        0,
    );
    assert(object.is_callable(getter));
}

//
// Defines the legacy accessors and methods of the exported Interface
// prototype in node's order, after question: the state accessors, then the
// editing and line methods node keeps there for older code.
//
pub fn define_legacy_methods(rt: *Runtime, state: Value, prototype: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    define_legacy_accessor(rt, state, prototype, "_decoder", "decoder");
    define_legacy_accessor(rt, state, prototype, "_line_buffer", "lineBuffer");
    define_legacy_accessor(rt, state, prototype, "_oldPrompt", "oldPrompt");
    define_legacy_accessor(rt, state, prototype, "_previousKey", "previousKey");
    define_legacy_accessor(rt, state, prototype, "_prompt", "prompt");
    define_legacy_accessor(rt, state, prototype, "_questionCallback", "questionCallback");
    define_legacy_accessor(rt, state, prototype, "_sawKeyPress", "sawKeyPress");
    define_legacy_accessor(rt, state, prototype, "_sawReturnAt", "sawReturnAt");
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_setRawMode",
        legacy_set_raw_mode_body,
        "[_setRawMode]",
        1,
    );
    _ = define_legacy_method(rt, prototype, state, "_onLine", legacy_on_line_body, "[_onLine]", 1);
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_writeToOutput",
        legacy_write_to_output_body,
        "[_writeToOutput]",
        1,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_addHistory",
        legacy_add_history_body,
        "[_addHistory]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_refreshLine",
        legacy_refresh_line_body,
        "[_refreshLine]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_normalWrite",
        legacy_normal_write_body,
        "[_normalWrite]",
        1,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_insertString",
        legacy_insert_string_body,
        "[_insertString]",
        1,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_tabComplete",
        legacy_tab_complete_body,
        "",
        1,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_wordLeft",
        legacy_word_left_body,
        "[_wordLeft]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_wordRight",
        legacy_word_right_body,
        "[_wordRight]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_deleteLeft",
        legacy_delete_left_body,
        "[_deleteLeft]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_deleteRight",
        legacy_delete_right_body,
        "[_deleteRight]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_deleteWordLeft",
        legacy_delete_word_left_body,
        "[_deleteWordLeft]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_deleteWordRight",
        legacy_delete_word_right_body,
        "[_deleteWordRight]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_deleteLineLeft",
        legacy_delete_line_left_body,
        "[_deleteLineLeft]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_deleteLineRight",
        legacy_delete_line_right_body,
        "[_deleteLineRight]",
        0,
    );
    _ = define_legacy_method(rt, prototype, state, "_line", legacy_line_body, "[_line]", 0);
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_historyNext",
        legacy_history_next_body,
        "[_historyNext]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_historyPrev",
        legacy_history_prev_body,
        "[_historyPrev]",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_getDisplayPos",
        legacy_get_display_pos_body,
        "[_getDisplayPos]",
        1,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_getCursorPos",
        get_cursor_pos_body,
        "getCursorPos",
        0,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_moveCursor",
        legacy_move_cursor_body,
        "[_moveCursor]",
        1,
    );
    _ = define_legacy_method(
        rt,
        prototype,
        state,
        "_ttyWrite",
        legacy_tty_write_body,
        "[_ttyWrite]",
        2,
    );
    assert(value_module.is_object(prototype));
}

//
// Defines the promisify custom function on the legacy question, as node
// gives it: a question function of two arguments returning a promise for
// the answer, under Symbol(nodejs.util.promisify.custom), enumerable,
// writable and configurable.
//
pub fn define_question_promisify(rt: *Runtime, state: Value, question: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(object.is_callable(question));
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const key = try node_tty.call_method(rt, symbol_global, "for", &.{
        node_shared.text_value(rt, "nodejs.util.promisify.custom"),
    });
    const made = node_shared.make_plain_function(
        rt,
        question_promisify_body,
        "question",
        2,
        state,
    );
    object.define_property_with_attributes(
        rt,
        question,
        key,
        made,
        attribute.default_data,
    );
    assert(object.is_callable(made));
}

//
// Makes the interface classes: a base Interface over EventEmitter holding the
// methods both interfaces share, the exported Interface over it with its
// callback question, a plain function as node's legacy constructor is, so a
// call without new makes an interface and its prototype property is writable,
// and the promises Interface over it with its promise question, a class as
// node's is. The three constructors sit in the shared
// state under Interface, BaseInterface and PromisesInterface.
//
pub fn create_interface_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try node_shared.property(rt, emitter, "prototype");
    const base_prototype = object.create_object(rt, emitter_prototype);
    const base = node_shared.create_class(
        rt,
        base_interface_constructor_body,
        "Interface",
        0,
        base_prototype,
        emitter,
        state,
    );
    node_shared.state_set(rt, state, "BaseInterface", base);
    try define_base_methods(rt, state, base_prototype);
    const prototype = object.create_object(rt, base_prototype);
    const interface = node_shared.make_plain_function(
        rt,
        interface_constructor_body,
        "Interface",
        4,
        state,
    );
    _ = try object.set_prototype_of(rt, interface, base);
    try node_shared.set_property(rt, interface, "prototype", prototype);
    node_shared.define_data(
        rt,
        prototype,
        "constructor",
        interface,
        attribute.writable | attribute.configurable,
    );
    node_shared.state_set(rt, state, "Interface", interface);
    const question = define_interface_method(
        rt,
        prototype,
        state,
        "question",
        question_body,
        3,
        true,
    );
    try define_question_promisify(rt, state, question);
    try define_legacy_methods(rt, state, prototype);
    const promises_prototype = object.create_object(rt, base_prototype);
    const promises_interface = node_shared.create_class(
        rt,
        promises_interface_constructor_body,
        "Interface",
        0,
        promises_prototype,
        base,
        state,
    );
    node_shared.state_set(rt, state, "PromisesInterface", promises_interface);
    _ = define_interface_method(
        rt,
        promises_prototype,
        state,
        "question",
        promises_question_body,
        1,
        false,
    );
    assert(object.is_callable(interface));
    assert(object.is_callable(promises_interface));
}

//
// Defines the methods and accessors of the base interface prototype in node's
// order: columns, setPrompt, getPrompt, setupHistoryManager, prompt, close,
// pause, resume, write, clearLine and getCursorPos, then the async iterator
// and dispose symbols.
//
pub fn define_base_methods(rt: *Runtime, state: Value, prototype: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    node_shared.define_accessor_on(
        rt,
        prototype,
        "columns",
        columns_getter_body,
        null,
        state,
        false,
    );
    _ = define_interface_method(rt, prototype, state, "setPrompt", set_prompt_body, 1, false);
    _ = define_interface_method(rt, prototype, state, "getPrompt", get_prompt_body, 0, false);
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "setupHistoryManager",
        setup_history_manager_body,
        1,
        false,
    );
    _ = define_interface_method(rt, prototype, state, "prompt", prompt_body, 1, false);
    _ = define_interface_method(rt, prototype, state, "close", close_body, 0, false);
    _ = define_interface_method(rt, prototype, state, "pause", pause_body, 0, false);
    _ = define_interface_method(rt, prototype, state, "resume", resume_body, 0, false);
    _ = define_interface_method(rt, prototype, state, "write", write_body, 2, false);
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "clearLine",
        interface_clear_line_body,
        0,
        false,
    );
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "getCursorPos",
        get_cursor_pos_body,
        0,
        false,
    );
    try define_symbol_method(rt, state, prototype, .async_iterator, async_iterator_body, false);
    try define_symbol_method(rt, state, prototype, .dispose, dispose_body, true);
    assert(value_module.is_object(prototype));
}

//
// Defines a method keyed by a well-known symbol on a prototype, named as node
// names it, writable and configurable and enumerable only when `enumerable`
// is set.
//
pub fn define_symbol_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    which: runtime_state.WellKnownSymbol,
    comptime body: define.NativeBody,
    enumerable: bool,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    const key = runtime_state.well_known_symbol_value(rt, which);
    const name = define.symbol_function_name(rt, key, "");
    const made = define.create_function(rt, body, name, 0);
    define.slots_of(made)[0] = state;
    var attributes = attribute.writable | attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    object.define_property_with_attributes(rt, prototype, key, made, attributes);
    assert(define.slots_of(made)[0] == state);
}

//
// Makes the Readline class of node:readline/promises, with cursorTo,
// moveCursor, clearLine, clearScreenDown, commit and rollback on its
// prototype, none of them enumerable, as node's class gives them.
//
pub fn create_readline_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        readline_constructor_body,
        "Readline",
        1,
        prototype,
        0,
        state,
    );
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "cursorTo",
        readline_cursor_to_body,
        1,
        false,
    );
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "moveCursor",
        readline_move_cursor_body,
        2,
        false,
    );
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "clearLine",
        readline_clear_line_body,
        1,
        false,
    );
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "clearScreenDown",
        readline_clear_screen_down_body,
        0,
        false,
    );
    _ = define_interface_method(rt, prototype, state, "commit", readline_commit_body, 0, false);
    _ = define_interface_method(
        rt,
        prototype,
        state,
        "rollback",
        readline_rollback_body,
        0,
        false,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// clearLine(stream, dir, callback): writes the clearLine sequence to
// `stream` and gives what write gives.
//
pub fn clear_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try node_tty.clear_line_stream(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// clearScreenDown(stream, callback): writes the clearScreenDown sequence to
// `stream` and gives what write gives.
//
pub fn clear_screen_down_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try node_tty.clear_screen_down_stream(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// cursorTo(stream, x, y, callback): writes the cursorTo sequence to `stream`
// and gives what write gives.
//
pub fn cursor_to_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try node_tty.cursor_to_stream(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// moveCursor(stream, dx, dy, callback): writes the moveCursor sequence to
// `stream` and gives what write gives.
//
pub fn move_cursor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try node_tty.move_cursor_stream(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns how many units the text `value` holds. The value must be a string.
//
pub fn text_length(value: Value) u32 {
    assert(value_module.is_string(value));
    const length = string.length_of(value);
    assert(length <= string.length_max);
    return length;
}

//
// Returns the units of text `value` from `start` up to `end`, with both cut
// to the text's length.
//
pub fn text_slice(rt: *Runtime, value: Value, start: u32, end: u32) Value {
    const length = text_length(value);
    var held_start = start;
    if (held_start > length) {
        held_start = length;
    }
    var held_end = end;
    if (held_end > length) {
        held_end = length;
    }
    if (held_end < held_start) {
        held_end = held_start;
    }
    return string.substring(rt, value, held_start, held_end);
}

//
// Returns two texts joined into one.
//
pub fn text_join(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    assert(value_module.is_string(left));
    assert(value_module.is_string(right));
    const made = try string.concat(rt, left, right);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns the unit of text `value` at `index`, or zero past its end.
//
pub fn text_unit(rt: *Runtime, value: Value, index: u32) u16 {
    assert(value_module.is_string(value));
    if (index >= text_length(value)) {
        return 0;
    }
    const units = string.units_of(rt, value);
    return string.unit_at(units, index);
}

//
// Returns whether text `value` holds `text` at `index`.
//
pub fn text_holds_at(rt: *Runtime, value: Value, index: u32, text: []const u8) bool {
    assert(value_module.is_string(value));
    assert(text.len > 0);
    if (index + text.len > text_length(value)) {
        return false;
    }
    const slice = text_slice(rt, value, index, index + @as(u32, @intCast(text.len)));
    return string.equals_latin1(rt, slice, text);
}

//
// Returns the first index at or after `start` where text `value` holds a
// line ending, a carriage return or a line feed, or null when it holds none.
//
pub fn line_ending_at(rt: *Runtime, value: Value, start: u32) ?u32 {
    assert(value_module.is_string(value));
    var index = start;
    const length = text_length(value);
    while (index < length) : (index += 1) {
        const unit = text_unit(rt, value, index);
        if (unit == '\n' or unit == '\r') {
            return index;
        }
    }
    return null;
}

//
// Returns the holder of the interface `this` is, or throws ERR_INVALID_THIS
// when the shared state's WeakMap holds no holder for it.
//
pub fn holder_of_this(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    return node_shared.instance_state(rt, state, "holders", this, "Interface");
}

//
// Returns the holder a closure holds in its second slot.
//
pub fn held_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = node_tty.held_of(call);
    assert(value_module.is_object(held));
    return held;
}

//
// createInterface(options) and createInterface(input, output, completer,
// terminal): a new Interface over the input and output streams the arguments
// name, as node's createInterface gives by constructing an Interface.
//
pub fn create_interface_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const interface = try make_interface(rt, state, call, "Interface");
    assert(value_module.is_object(interface));
    return node_shared.finish_construct(made, interface);
}

//
// createInterface of node:readline/promises: a new promises Interface over
// the streams the arguments name.
//
pub fn create_promises_interface_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const interface = try make_interface(rt, state, call, "PromisesInterface");
    assert(value_module.is_object(interface));
    return node_shared.finish_construct(made, interface);
}

//
// The Interface constructor: a new interface over the streams its arguments
// name, as createInterface gives. Called without new it gives a new
// interface too, as node's function constructor does.
//
pub fn interface_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const interface = try make_interface(rt, state, call, "Interface");
    assert(value_module.is_object(interface));
    return interface;
}

//
// The base Interface constructor, which the exported and promises interfaces
// sit over and which makes an interface the same way.
//
pub fn base_interface_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Interface");
    const interface = try make_interface(rt, state, call, "BaseInterface");
    assert(value_module.is_object(interface));
    return interface;
}

//
// The promises Interface constructor: a new promises interface over the
// streams its arguments name. Called without new it throws as a class
// constructor does.
//
pub fn promises_interface_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Interface");
    const interface = try make_interface(rt, state, call, "PromisesInterface");
    assert(value_module.is_object(interface));
    return interface;
}

//
// The completer wrapper node's legacy Interface puts around a completer
// whose length is not two: calls the completer it holds with the text and
// gives its result to the callback with a null error, as the arrow function
// node wraps it in does. A completer that throws throws through the wrapper.
//
pub fn completer_wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const completer = node_tty.field(rt, record, "completer");
    const result = try node_tty.call_value(rt, completer, undefined_value, &.{
        argument(call, 0),
    });
    const callback = argument(call, 1);
    _ = try node_tty.call_value(rt, callback, undefined_value, &.{ null_value, result });
    assert(node_tty.is_function(completer));
    return undefined_value;
}

//
// Returns a completer wrapped as node's legacy Interface wraps one whose
// length is not two, with the function name node gives the wrapper where it
// came from an options object or from the completer argument.
//
pub fn wrap_completer(
    rt: *Runtime,
    state: Value,
    completer: Value,
    function_name: []const u8,
) Value {
    assert(node_tty.is_function(completer));
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "completer", completer);
    const made = node_tty.make_closure(
        rt,
        completer_wrapper_body,
        function_name,
        2,
        state,
        record,
    );
    assert(object.is_callable(made));
    return made;
}

//
// Returns whether a completer value is a function whose length is not two,
// reading its length as node's legacy Interface reads it. A value that is no
// function is not wrapped.
//
pub fn completer_needs_wrap(rt: *Runtime, completer: Value) Thrown!bool {
    if (!node_tty.is_function(completer)) {
        return false;
    }
    const length = try node_shared.property(rt, completer, "length");
    if (value_module.is_number(length) and value_module.to_number_unchecked(length) == 2) {
        return false;
    }
    return true;
}

//
// Makes an interface of the class the shared state holds under `class_name`,
// from the call's arguments, following node's Interface and its internal
// constructor in their order. The legacy Interface first wraps a completer
// whose length is not two, in the options object where the options form
// carries it, which the options object then holds, or in the completer
// argument. The options form is taken where the first argument holds a
// truthy input property; any other first argument is the input stream, with
// output, completer and terminal after it, and a null or undefined first
// argument throws reading its history, as node's constructor does. Then the
// signal is validated, the history and its size, the tab size, the prompt,
// the escape code timeout and the crlf delay are read, the completer is
// validated, the interface's own properties are defined in node's order,
// the input is heard and resumed, a terminal input is put in raw mode, and
// a terminal output's resize events are heard. The history file work node's
// history manager does is not done here; the list is kept in memory.
//
pub fn make_interface(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    class_name: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(class_name.len > 0);
    var input = argument(call, 0);
    var output = argument(call, 1);
    var completer = argument(call, 2);
    var terminal_value = argument(call, 3);
    const legacy = std.mem.eql(u8, class_name, "Interface");
    if (legacy) {
        const options_input = try node_tty.optional_property(rt, input, "input");
        if (conversions.to_boolean(options_input)) {
            const options_completer = try node_tty.optional_property(rt, input, "completer");
            if (try completer_needs_wrap(rt, options_completer)) {
                const wrapped = wrap_completer(rt, state, options_completer, "");
                try node_shared.set_property(rt, input, "completer", wrapped);
            }
        } else {
            if (try completer_needs_wrap(rt, completer)) {
                completer = wrap_completer(rt, state, completer, "completer");
            }
        }
    }
    var options = input;
    const options_input = try node_tty.optional_property(rt, input, "input");
    if (conversions.to_boolean(options_input)) {
        input = try node_tty.optional_property(rt, options, "input");
        output = try node_tty.optional_property(rt, options, "output");
        completer = try node_tty.optional_property(rt, options, "completer");
        terminal_value = try node_tty.optional_property(rt, options, "terminal");
    } else {
        options = undefined_value;
        if (input == null_value or input == undefined_value) {
            var buffer: [96]u8 = undefined;
            var length = node_tty.append_text(&buffer, 0, "Cannot read properties of ");
            if (input == null_value) {
                length = node_tty.append_text(&buffer, length, "null");
            } else {
                length = node_tty.append_text(&buffer, length, "undefined");
            }
            length = node_tty.append_text(&buffer, length, " (reading 'history')");
            return errors.throw_type_error(rt, buffer[0..length]);
        }
    }
    const holder = node_tty.make_record(rt);
    node_tty.set_field(rt, holder, "state", state);
    try read_interface_options(rt, state, holder, options);
    if (completer != undefined_value and !node_tty.is_function(completer)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const name = node_shared.text_value(rt, "completer");
        return node_shared.throw_node_error(rt, constructor, &.{ name, completer });
    }
    var terminal = false;
    if (terminal_value != undefined_value) {
        terminal = conversions.to_boolean(terminal_value);
    } else {
        const is_tty = try node_tty.optional_property(rt, output, "isTTY");
        terminal = conversions.to_boolean(is_tty);
    }
    node_tty.set_field_bool(rt, holder, "terminal", terminal);
    node_tty.set_field(rt, holder, "input", input);
    node_tty.set_field(rt, holder, "output", output);
    node_tty.set_field(rt, holder, "completer", completer);
    var dumb = false;
    if (terminal) {
        dumb = terminal_is_dumb(rt);
    }
    node_tty.set_field_bool(rt, holder, "dumb", dumb);
    const constructor = try node_shared.state_get(rt, state, class_name);
    const class_prototype = try node_shared.property(rt, constructor, "prototype");
    var prototype = class_prototype;
    if (call.new_target != undefined_value) {
        prototype = try node_shared.prototype_from_new_target(rt, call, class_prototype);
    }
    const interface = object.create_object(rt, prototype);
    const data_attributes = attribute.default_data;
    node_shared.define_data(rt, interface, "isCompletionEnabled", true_value, data_attributes);
    const escape_timeout = node_tty.field(rt, holder, "escapeCodeTimeout");
    node_shared.define_data(rt, interface, "escapeCodeTimeout", escape_timeout, data_attributes);
    const tab_size = node_tty.field(rt, holder, "tabSize");
    node_shared.define_data(rt, interface, "tabSize", tab_size, data_attributes);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try function.call(rt, emitter, interface, &.{});
    node_tty.set_field(rt, holder, "interface", interface);
    try define_interface_properties(rt, state, holder, interface);
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ interface, holder });
    try attach_input(rt, state, holder);
    const signal = node_tty.field(rt, holder, "signal");
    if (value_module.is_object(signal)) {
        try hear_interface_signal(rt, state, holder, signal);
    }
    assert(value_module.is_object(interface));
    return interface;
}

//
// Returns whether the process environment's TERM is "dumb", as node's legacy
// Interface checks it for a terminal interface. The process global's env
// object is read where it is there, and the platform layer where it is not.
//
pub fn terminal_is_dumb(rt: *Runtime) bool {
    const process = node_shared.read_global(rt, "process") catch {
        _ = node_tty.take_exception(rt);
        var buffer: [64]u8 = undefined;
        const held = platform_module.environment_variable(&rt.platform, "TERM", &buffer);
        if (held) |text| {
            return std.mem.eql(u8, text, "dumb");
        }
        return false;
    };
    const env = node_tty.optional_property(rt, process, "env") catch {
        _ = node_tty.take_exception(rt);
        return false;
    };
    const term = node_tty.optional_property(rt, env, "TERM") catch {
        _ = node_tty.take_exception(rt);
        return false;
    };
    if (!value_module.is_string(term)) {
        return false;
    }
    return string.equals_latin1(rt, term, "dumb");
}

//
// Hears an interface options signal: aborting it closes the interface, as
// node's constructor arranges. A signal that has aborted already closes the
// interface at once through the same listener path node's addAbortListener
// takes.
//
pub fn hear_interface_signal(
    rt: *Runtime,
    state: Value,
    holder: Value,
    signal: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_object(signal));
    const listener = node_tty.make_closure(
        rt,
        interface_signal_abort_body,
        "onabort",
        0,
        state,
        holder,
    );
    node_tty.set_field(rt, holder, "signalListener", listener);
    const aborted = try node_tty.optional_property(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        try close_interface(rt, holder);
        return;
    }
    const add = try node_tty.optional_property(rt, signal, "addEventListener");
    if (node_tty.is_function(add)) {
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "once", true_value);
        _ = try node_tty.call_value(rt, add, signal, &.{
            define.key_of(rt, "abort"),
            listener,
            options,
        });
    }
    assert(value_module.is_object(listener));
}

//
// An interface options signal's abort event: closes the interface.
//
pub fn interface_signal_abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    try close_interface(rt, holder);
    assert(node_tty.field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// Reads the options an interface keeps from its options object into its
// holder, in node's order and with node's defaults and validation: the
// signal, the history list and its size, whether duplicates are removed,
// the colouring function, the tab size, the prompt, the escape code timeout
// and the crlf delay. Where there is no options object the defaults stand.
// The prompt is kept as it was given, as node keeps it.
//
pub fn read_interface_options(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const signal = try node_tty.optional_property(rt, options, "signal");
    if (conversions.to_boolean(signal)) {
        const validate = try node_shared.state_get(rt, state, "validateAbortSignal");
        const name = node_shared.text_value(rt, "options.signal");
        _ = try node_tty.call_value(rt, validate, undefined_value, &.{ signal, name });
    }
    node_tty.set_field(rt, holder, "signal", signal);
    const given_size = try node_tty.optional_property(rt, options, "historySize");
    const given_history = try node_tty.optional_property(rt, options, "history");
    var history = node_shared.make_array(rt);
    if (given_history != undefined_value) {
        if (!try is_array_value(rt, given_history)) {
            const expected = node_shared.text_value(rt, "Array");
            return node_tty.throw_invalid_arg_type(rt, state, "history", expected, given_history);
        }
        history = given_history;
    }
    var history_size: f64 = 30;
    if (given_size != undefined_value) {
        if (!value_module.is_number(given_size)) {
            const expected = node_shared.text_value(rt, "number");
            return node_tty.throw_invalid_arg_type(rt, state, "size", expected, given_size);
        }
        history_size = value_module.to_number_unchecked(given_size);
        if (history_size < 0) {
            const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
            const name = node_shared.text_value(rt, "size");
            const range = node_shared.text_value(rt, ">= 0");
            return node_shared.throw_node_error(rt, constructor, &.{ name, range, given_size });
        }
    }
    node_tty.set_field(rt, holder, "history", history);
    node_tty.set_field_number(rt, holder, "historySize", history_size);
    const remove_duplicates = try node_tty.optional_property(
        rt,
        options,
        "removeHistoryDuplicates",
    );
    node_tty.set_field_bool(
        rt,
        holder,
        "removeHistoryDuplicates",
        conversions.to_boolean(remove_duplicates),
    );
    const colorize = try node_tty.optional_property(rt, options, "colorize");
    node_tty.set_field(rt, holder, "colorize", colorize);
    var tab_size: f64 = 8;
    const given_tab = try node_tty.optional_property(rt, options, "tabSize");
    if (given_tab != undefined_value) {
        if (!node_tty.is_integer_in_range(given_tab, 1, 4294967295)) {
            return node_tty.throw_invalid_integer(
                rt,
                state,
                "tabSize",
                given_tab,
                1,
                4294967295,
            );
        }
        tab_size = value_module.to_number_unchecked(given_tab);
    }
    node_tty.set_field_number(rt, holder, "tabSize", tab_size);
    var prompt = node_shared.text_value(rt, "> ");
    const given_prompt = try node_tty.optional_property(rt, options, "prompt");
    if (given_prompt != undefined_value) {
        prompt = given_prompt;
    }
    node_tty.set_field(rt, holder, "prompt", prompt);
    node_tty.set_field(rt, holder, "oldPrompt", prompt);
    var escape_timeout: f64 = 500;
    const given_timeout = try node_tty.optional_property(rt, options, "escapeCodeTimeout");
    if (given_timeout != undefined_value) {
        var valid = false;
        if (value_module.is_number(given_timeout)) {
            const held = value_module.to_number_unchecked(given_timeout);
            if (!std.math.isNan(held) and !std.math.isInf(held)) {
                valid = true;
                escape_timeout = held;
            }
        }
        if (!valid) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const name = node_shared.text_value(rt, "input.escapeCodeTimeout");
            const received = value_module.from_number(500);
            return node_shared.throw_node_error(rt, constructor, &.{ name, received });
        }
    }
    node_tty.set_field_number(rt, holder, "escapeCodeTimeout", escape_timeout);
    var crlf_delay: f64 = 100;
    const given_delay = try node_tty.optional_property(rt, options, "crlfDelay");
    if (given_delay != undefined_value) {
        const held = try conversions.to_number(rt, given_delay);
        if (std.math.isNan(held) or held > crlf_delay) {
            crlf_delay = held;
        }
    }
    return finish_interface_options(rt, state, holder, crlf_delay);
}

//
// Finishes an interface holder's starting state once its options are read:
// the line being edited, the question and iterator state, the editing
// stacks and the decoder, each at the value node's constructor gives it.
//
pub fn finish_interface_options(
    rt: *Runtime,
    state: Value,
    holder: Value,
    crlf_delay: f64,
) Thrown!void {
    assert(value_module.is_object(holder));
    node_tty.set_field_number(rt, holder, "crlfDelay", crlf_delay);
    node_tty.set_field_number(rt, holder, "historyIndex", -1);
    node_tty.set_field(rt, holder, "line", node_shared.text_value(rt, ""));
    node_tty.set_field_number(rt, holder, "cursor", 0);
    node_tty.set_field(rt, holder, "lineBuffer", node_shared.text_value(rt, ""));
    node_tty.set_field(rt, holder, "savedLine", node_shared.text_value(rt, ""));
    node_tty.set_field(rt, holder, "killRing", node_shared.make_array(rt));
    node_tty.set_field_number(rt, holder, "killRingCursor", 0);
    node_tty.set_field_bool(rt, holder, "yanking", false);
    node_tty.set_field(rt, holder, "undoStack", node_shared.make_array(rt));
    node_tty.set_field(rt, holder, "redoStack", node_shared.make_array(rt));
    node_tty.set_field(rt, holder, "previousKey", null_value);
    node_tty.set_field_number(rt, holder, "previousCursorCols", -1);
    node_tty.set_field_number(rt, holder, "prevRows", 0);
    node_tty.set_field(rt, holder, "substringSearch", null_value);
    node_tty.set_field_bool(rt, holder, "isMultiline", false);
    node_tty.set_field_bool(rt, holder, "lastCommandErrored", false);
    node_tty.set_field(rt, holder, "questionCallback", null_value);
    node_tty.set_field(rt, holder, "questionResolve", undefined_value);
    node_tty.set_field(rt, holder, "questionReject", undefined_value);
    node_tty.set_field(rt, holder, "questionSignal", undefined_value);
    node_tty.set_field(rt, holder, "iteratorQueue", node_shared.make_array(rt));
    node_tty.set_field(rt, holder, "iteratorWaiters", node_shared.make_array(rt));
    node_tty.set_field(rt, holder, "iteratorError", undefined_value);
    node_tty.set_field_bool(rt, holder, "closed", false);
    node_tty.set_field_bool(rt, holder, "paused", false);
    node_tty.set_field_bool(rt, holder, "iteratorDone", false);
    node_tty.set_field_bool(rt, holder, "iteratorCreated", false);
    node_tty.set_field(rt, holder, "iterator", undefined_value);
    node_tty.set_field_bool(rt, holder, "iteratorThrown", false);
    node_tty.set_field_bool(rt, holder, "sawKeyPress", false);
    node_tty.set_field_number(rt, holder, "sawReturnAt", 0);
    node_tty.set_field_bool(rt, holder, "tabListShown", false);
    node_tty.set_field_bool(rt, holder, "rawModeSet", false);
    node_tty.set_field_bool(rt, holder, "cursorOwn", false);
    node_tty.set_field(rt, holder, "buffer", node_shared.text_value(rt, ""));
    node_tty.set_field(rt, holder, "questionDisposable", undefined_value);
    node_tty.set_field(rt, holder, "iteratorRejecters", node_shared.make_array(rt));
    const decoder_constructor = try node_shared.state_get(rt, state, "StringDecoder");
    const decoder = try function.construct(
        rt,
        decoder_constructor,
        &.{node_shared.text_value(rt, "utf8")},
        decoder_constructor,
    );
    node_tty.set_field(rt, holder, "decoder", decoder);
    assert(value_module.is_object(decoder));
}

//
// Returns whether `value` is an array, through Array.isArray as node's
// history validation checks it.
//
pub fn is_array_value(rt: *Runtime, value: Value) Thrown!bool {
    const array_global = try node_shared.read_global(rt, "Array");
    const result = try node_tty.call_method(rt, array_global, "isArray", &.{value});
    return result == true_value;
}

//
// Returns property `name` of `target` as a plain read does, throwing the
// TypeError a read of null or undefined throws and naming `name`, and boxing
// any other primitive as a plain read does.
//
pub fn property_required(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (target == null_value or target == undefined_value) {
        var buffer: [128]u8 = undefined;
        var length = node_tty.append_text(&buffer, 0, "Cannot read properties of ");
        if (target == null_value) {
            length = node_tty.append_text(&buffer, length, "null");
        } else {
            length = node_tty.append_text(&buffer, length, "undefined");
        }
        length = node_tty.append_text(&buffer, length, " (reading '");
        length = node_tty.append_text(&buffer, length, name);
        length = node_tty.append_text(&buffer, length, "')");
        return errors.throw_type_error(rt, buffer[0..length]);
    }
    if (!value_module.is_object(target)) {
        const boxed = try conversions.to_object(rt, target);
        return node_shared.property(rt, boxed, name);
    }
    return node_shared.property(rt, target, name);
}

//
// Reads the interface properties node reads at use time into the holder, so
// a program's assignment to line, cursor, input, output, completer, terminal
// or the numeric options is the value the next method works with, as node's
// methods read those properties from the interface itself. The holder is
// the holder field in place of node's symbol-keyed fields, which is why this copying
// stands where node reads the property directly.
//
pub fn sync_from_interface(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const interface = node_tty.field(rt, holder, "interface");
    if (!value_module.is_object(interface)) {
        return;
    }
    const line = try node_shared.property(rt, interface, "line");
    if (value_module.is_string(line)) {
        node_tty.set_field(rt, holder, "line", line);
    }
    const cursor = try node_shared.property(rt, interface, "cursor");
    if (value_module.is_number(cursor)) {
        node_tty.set_field_number(rt, holder, "cursor", value_module.to_number_unchecked(cursor));
        node_tty.set_field_bool(rt, holder, "cursorOwn", true);
    }
    const input = try node_shared.property(rt, interface, "input");
    node_tty.set_field(rt, holder, "input", input);
    const output = try node_shared.property(rt, interface, "output");
    node_tty.set_field(rt, holder, "output", output);
    const completer = try node_shared.property(rt, interface, "completer");
    node_tty.set_field(rt, holder, "completer", completer);
    const terminal = try node_shared.property(rt, interface, "terminal");
    node_tty.set_field_bool(rt, holder, "terminal", conversions.to_boolean(terminal));
    const enabled = try node_shared.property(rt, interface, "isCompletionEnabled");
    node_tty.set_field_bool(rt, holder, "isCompletionEnabled", conversions.to_boolean(enabled));
    const names = [_][]const u8{ "crlfDelay", "tabSize", "escapeCodeTimeout" };
    for (names) |name| {
        const held = try node_shared.property(rt, interface, name);
        if (value_module.is_number(held)) {
            node_tty.set_field_number(rt, holder, name, value_module.to_number_unchecked(held));
        }
    }
    const manager = try node_shared.property(rt, interface, "historyManager");
    if (value_module.is_object(manager)) {
        node_tty.set_field(rt, holder, "historyManager", manager);
    }
    assert(value_module.is_object(interface));
}

//
// Writes the holder fields node keeps as interface properties back to the
// interface, so a program reading line, cursor, input, output, completer,
// terminal or the numeric options sees the values the methods just used.
// The cursor is written only where the interface holds one, as a line
// interface holds no cursor property in node.
//
pub fn publish_to_interface(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const interface = node_tty.field(rt, holder, "interface");
    if (!value_module.is_object(interface)) {
        return;
    }
    const line = node_tty.field(rt, holder, "line");
    if (value_module.is_string(line)) {
        try node_shared.set_property(rt, interface, "line", line);
    }
    if (node_tty.field_bool(rt, holder, "terminal") or
        node_tty.field_bool(rt, holder, "cursorOwn"))
    {
        const cursor = node_tty.field(rt, holder, "cursor");
        try node_shared.set_property(rt, interface, "cursor", cursor);
    }
    const names = [_][]const u8{
        "input",
        "output",
        "completer",
        "crlfDelay",
        "tabSize",
        "escapeCodeTimeout",
        "historyManager",
    };
    for (names) |name| {
        const held = node_tty.field(rt, holder, name);
        if (held != undefined_value or std.mem.eql(u8, name, "completer")) {
            try node_shared.set_property(rt, interface, name, held);
        }
    }
    const terminal = node_tty.field(rt, holder, "terminal");
    try node_shared.set_property(rt, interface, "terminal", terminal);
    const enabled = node_tty.field(rt, holder, "isCompletionEnabled");
    if (enabled == true_value or enabled == false_value) {
        try node_shared.set_property(rt, interface, "isCompletionEnabled", enabled);
    }
    assert(value_module.is_object(interface));
}

//
// Throws the ERR_USE_AFTER_CLOSE error node's interface methods throw once
// the interface has closed, with node's message.
//
pub fn throw_use_after_close(rt: *Runtime) Thrown {
    const message = "readline was closed";
    return node_tty.throw_coded_error(rt, "Error", "ERR_USE_AFTER_CLOSE", message);
}

//
// Returns the current time in milliseconds, as Date.now gives it, for the
// carriage return bookkeeping node's line handling keeps.
//
pub fn date_now(rt: *Runtime) Thrown!f64 {
    const date = try node_shared.read_global(rt, "Date");
    const held = try node_tty.call_method(rt, date, "now", &.{});
    assert(value_module.is_number(held));
    return value_module.to_number_unchecked(held);
}

//
// Defines an interface's own properties in node's order, after the event
// emitter properties its constructor made: isCompletionEnabled,
// escapeCodeTimeout and tabSize go before those in node, so they are defined
// first here and the emitter properties follow in the order the emitter
// constructor made them. Then historyManager, the history accessors, line,
// output, input, crlfDelay, completer, terminal and, for a terminal
// interface, cursor.
//
pub fn define_interface_properties(
    rt: *Runtime,
    state: Value,
    holder: Value,
    interface: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(interface));
    const data = attribute.default_data;
    const manager = try make_history_manager(rt, state, holder);
    node_tty.set_field(rt, holder, "historyManager", manager);
    node_shared.define_data(rt, interface, "historyManager", manager, data);
    try define_holder_accessor(rt, state, holder, interface, "history", true);
    try define_holder_accessor(rt, state, holder, interface, "historyIndex", true);
    try define_holder_accessor(rt, state, holder, interface, "historySize", false);
    try define_holder_accessor(rt, state, holder, interface, "isFlushing", false);
    node_shared.define_data(rt, interface, "line", node_shared.text_value(rt, ""), data);
    node_shared.define_data(rt, interface, "output", node_tty.field(rt, holder, "output"), data);
    node_shared.define_data(rt, interface, "input", node_tty.field(rt, holder, "input"), data);
    const crlf_delay = node_tty.field(rt, holder, "crlfDelay");
    node_shared.define_data(rt, interface, "crlfDelay", crlf_delay, data);
    const completer = node_tty.field(rt, holder, "completer");
    node_shared.define_data(rt, interface, "completer", completer, data);
    const terminal = node_tty.field(rt, holder, "terminal");
    node_shared.define_data(rt, interface, "terminal", terminal, data);
    if (node_tty.field_bool(rt, holder, "terminal")) {
        node_shared.define_data(rt, interface, "cursor", value_module.from_number(0), data);
    }
    assert(value_module.is_object(manager));
}

//
// Defines an accessor named `name` on an interface, enumerable and
// configurable as node's history accessors are, reading and, when
// `writable` is set, writing the holder field of the same name. The getter
// is named get and the setter set, as node's are.
//
pub fn define_holder_accessor(
    rt: *Runtime,
    state: Value,
    holder: Value,
    interface: Value,
    name: []const u8,
    writable: bool,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(interface));
    const getter = make_holder_function(rt, state, holder, name, holder_getter_body, "get", 0);
    var setter = undefined_value;
    if (writable) {
        setter = make_holder_function(rt, state, holder, name, holder_setter_body, "set", 1);
    }
    const attributes = attribute.enumerable | attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        interface,
        define.key_of(rt, name),
        getter,
        setter,
        attributes,
    );
    assert(object.is_callable(getter));
}

//
// Makes a function holding the shared state, a holder and a field name in its
// three slots, for an accessor over a holder field.
//
pub fn make_holder_function(
    rt: *Runtime,
    state: Value,
    holder: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(holder));
    const made = node_tty.make_closure(rt, body, function_name, length, state, holder);
    define.slots_of(made)[2] = node_shared.text_value(rt, name);
    assert(define.slots_of(made)[1] == holder);
    return made;
}

//
// Returns the field name a holder accessor function was made with, from its
// third slot, as text the caller reads before the next allocation.
//
pub fn holder_field_name(rt: *Runtime, call: *const NativeCall) []const u8 {
    assert(value_module.is_object(call.callee));
    const name = define.slots_of(call.callee)[2];
    assert(value_module.is_string(name));
    const units = string.units_of(rt, name);
    if (units.latin1) |held| {
        return held;
    }
    return "";
}

//
// The getter of a history accessor: the holder field it was made for, or
// false for isFlushing, which no history file work sets here.
//
pub fn holder_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const name = holder_field_name(rt, call);
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "isFlushing")) {
        return false_value;
    }
    if (std.mem.eql(u8, name, "size")) {
        return node_tty.field(rt, holder, "historySize");
    }
    if (std.mem.eql(u8, name, "index")) {
        return node_tty.field(rt, holder, "historyIndex");
    }
    const value = node_tty.field(rt, holder, name);
    assert(value != value_module.empty_value);
    return value;
}

//
// The setter of a history accessor: stores the value in the holder field it
// was made for. Setting history replaces the list the interface navigates.
//
pub fn holder_setter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const name = holder_field_name(rt, call);
    assert(name.len > 0);
    var field_name = name;
    if (std.mem.eql(u8, name, "index")) {
        field_name = "historyIndex";
    }
    node_tty.set_field(rt, holder, field_name, argument(call, 0));
    assert(node_tty.field(rt, holder, field_name) == argument(call, 0));
    return undefined_value;
}

//
// Returns the WeakMap the shared state holds under `name`, making it where
// the state holds none yet, for the history managers and their class, which
// are made on first use rather than when the module is evaluated.
//
pub fn state_weak_map(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const held = try node_shared.state_get(rt, state, name);
    if (!value_module.is_object(held)) {
        const made = try node_shared.make_weak_map(rt);
        node_shared.state_set(rt, state, name, made);
        return made;
    }
    return held;
}

//
// Defines an accessor named `name` on the history manager prototype, neither
// enumerable nor configurable as node's ReplHistory accessors are, with the
// getter and setter names node gives them. The field name sits in each
// function's third slot, as the interface history accessors hold theirs.
//
pub fn define_manager_accessor(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    writable: bool,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    var buffer: [32]u8 = undefined;
    var length = node_tty.append_text(&buffer, 0, "get ");
    length = node_tty.append_text(&buffer, length, name);
    const getter = make_holder_function(
        rt,
        state,
        state,
        name,
        manager_getter_body,
        buffer[0..length],
        0,
    );
    var setter = undefined_value;
    if (writable) {
        length = node_tty.append_text(&buffer, 0, "set ");
        length = node_tty.append_text(&buffer, length, name);
        setter = make_holder_function(
            rt,
            state,
            state,
            name,
            manager_setter_body,
            buffer[0..length],
            1,
        );
    }
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, name),
        getter,
        setter,
        attribute.configurable,
    );
    assert(object.is_callable(getter));
}

//
// Returns the ReplHistory class the shared state holds, making it on first
// use: a class of length two whose prototype holds initialize, addHistory,
// the navigation methods and closeHandle in node's order, none enumerable,
// then the size, isFlushing, history and index accessors. The class itself
// is not exported; an interface's historyManager is an instance of it.
//
pub fn history_manager_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const held = try node_shared.state_get(rt, state, "ReplHistory");
    if (!value_module.is_object(held)) {
        const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
        const prototype = object.create_object(rt, object_prototype);
        const constructor = node_shared.create_class(
            rt,
            history_manager_constructor_body,
            "ReplHistory",
            2,
            prototype,
            0,
            state,
        );
        node_shared.state_set(rt, state, "ReplHistory", constructor);
        const methods = [_]struct {
            name: []const u8,
            body: define.NativeBody,
            length: u32,
        }{
            .{ .name = "initialize", .body = history_initialize_body, .length = 1 },
            .{ .name = "addHistory", .body = history_add_body, .length = 2 },
            .{ .name = "canNavigateToNext", .body = history_can_next_body, .length = 0 },
            .{ .name = "navigateToNext", .body = history_next_body, .length = 1 },
            .{
                .name = "canNavigateToPrevious",
                .body = history_can_previous_body,
                .length = 0,
            },
            .{ .name = "navigateToPrevious", .body = history_previous_body, .length = 0 },
            .{ .name = "closeHandle", .body = history_close_body, .length = 0 },
        };
        inline for (methods) |method| {
            _ = define_interface_method(
                rt,
                prototype,
                state,
                method.name,
                method.body,
                method.length,
                false,
            );
        }
        define_manager_accessor(rt, state, prototype, "size", false);
        define_manager_accessor(rt, state, prototype, "isFlushing", false);
        define_manager_accessor(rt, state, prototype, "history", true);
        define_manager_accessor(rt, state, prototype, "index", true);
        return constructor;
    }
    assert(object.is_callable(held));
    return held;
}

//
// The ReplHistory constructor: an instance over the holder its second slot
// holds where an interface made it, and over a fresh holder where a program
// constructs one directly, which node's class does not export for. No
// history file is read or written; the list is kept in memory, which is the
// difference from node this module documents and reports.
//
pub fn history_manager_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "ReplHistory");
    const constructor = try history_manager_class(rt, state);
    const class_prototype = try node_shared.property(rt, constructor, "prototype");
    var prototype = class_prototype;
    if (call.new_target != undefined_value) {
        prototype = try node_shared.prototype_from_new_target(rt, call, class_prototype);
    }
    const made = object.create_object(rt, prototype);
    var holder = define.slots_of(call.callee)[1];
    if (!value_module.is_object(holder)) {
        holder = node_tty.make_record(rt);
        node_tty.set_field(rt, holder, "state", state);
        node_tty.set_field(rt, holder, "history", node_shared.make_array(rt));
        node_tty.set_field_number(rt, holder, "historyIndex", -1);
        node_tty.set_field_number(rt, holder, "historySize", 30);
        node_tty.set_field_bool(rt, holder, "removeHistoryDuplicates", false);
        node_tty.set_field(rt, holder, "line", node_shared.text_value(rt, ""));
        node_tty.set_field(rt, holder, "savedLine", node_shared.text_value(rt, ""));
        node_tty.set_field(rt, holder, "substringSearch", null_value);
        node_tty.set_field(rt, holder, "interface", undefined_value);
    }
    const managers = try state_weak_map(rt, state, "historyManagers");
    _ = try node_shared.call_weak_map(rt, managers, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder of the history manager `this` is, or throws
// ERR_INVALID_THIS where the shared state's WeakMap holds no holder for it,
// as a private field read does in node, with jsn's error in its place.
//
pub fn manager_holder_of_this(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const managers = try state_weak_map(rt, state, "historyManagers");
    var holder = undefined_value;
    if (value_module.is_object(this)) {
        holder = try node_shared.call_weak_map(rt, managers, "get", &.{this});
    }
    if (!value_module.is_object(holder)) {
        return node_shared.throw_invalid_this(rt, state, "ReplHistory");
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// A history manager accessor's getter: the holder field it was made for,
// with size reading the history size, index the history index and isFlushing
// false, as no history file work sets it here.
//
pub fn manager_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    const name = holder_field_name(rt, call);
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "isFlushing")) {
        return false_value;
    }
    if (std.mem.eql(u8, name, "size")) {
        return node_tty.field(rt, holder, "historySize");
    }
    if (std.mem.eql(u8, name, "index")) {
        return node_tty.field(rt, holder, "historyIndex");
    }
    const value = node_tty.field(rt, holder, name);
    assert(value != value_module.empty_value);
    return value;
}

//
// A history manager accessor's setter: stores the value in the holder field
// it was made for, with index writing the history index.
//
pub fn manager_setter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    const name = holder_field_name(rt, call);
    assert(name.len > 0);
    var field_name = name;
    if (std.mem.eql(u8, name, "index")) {
        field_name = "historyIndex";
    }
    node_tty.set_field(rt, holder, field_name, argument(call, 0));
    assert(node_tty.field(rt, holder, field_name) == argument(call, 0));
    return undefined_value;
}

//
// Makes the history manager an interface holds: an instance of ReplHistory
// over the interface's holder, so its history, index, size and isFlushing
// accessors and navigation methods work on the interface's history list, as
// node's does. No history file is read or written here.
//
pub fn make_history_manager(rt: *Runtime, state: Value, holder: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const constructor = try history_manager_class(rt, state);
    define.slots_of(constructor)[1] = holder;
    const made = try function.construct(rt, constructor, &.{}, constructor);
    define.slots_of(constructor)[1] = undefined_value;
    assert(value_module.is_object(made));
    return made;
}

//
// setupHistoryManager(path): gives the interface a new history manager, as
// node's does, keeping the history list and index it holds. A null or
// undefined path throws reading its history, as node's does. No history file
// is read or written here, which is the difference from node this module
// documents and reports; the list stays in memory.
//
pub fn setup_history_manager_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const path = argument(call, 0);
    if (path == undefined_value) {
        return property_required(rt, path, "history");
    }
    if (path == null_value) {
        return property_required(rt, path, "history");
    }
    node_tty.set_field(rt, holder, "history", node_shared.make_array(rt));
    node_tty.set_field_number(rt, holder, "historyIndex", -1);
    const manager = try make_history_manager(rt, state, holder);
    node_tty.set_field(rt, holder, "historyManager", manager);
    try publish_to_interface(rt, holder);
    assert(value_module.is_object(manager));
    return undefined_value;
}

//
// The history manager's initialize method: a null or undefined argument
// throws reading its history, as setupHistoryManager's does, and any other
// argument leaves the list as it stands, as no history file is read here.
//
pub fn history_initialize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    assert(value_module.is_object(holder));
    assert(argument(call, 0) != value_module.empty_value);
    return undefined_value;
}

//
// The history manager's addHistory method: adds the line being edited to
// the history list and gives the line back, as node's manager does for the
// line its interface submits. The multiline and errored arguments node
// passes change nothing here, as no history file is written.
//
pub fn history_add_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    assert(value_module.is_string(line));
    try add_history(rt, holder, line);
    return line;
}

//
// The history manager's canNavigateToNext method: whether the history index
// stands at an entry or past the oldest place a search with no match left
// it, so a move to a newer entry or back to the saved line can be made.
//
pub fn history_can_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    const index = node_tty.field_number(rt, holder, "historyIndex");
    assert(index >= -1);
    return value_module.from_boolean(index > -1);
}

//
// The history manager's navigateToNext method: moves to the newer history
// entry the substring search names, or to the saved line, and gives it.
//
pub fn history_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    const line = try history_navigate(rt, holder, -1, argument(call, 0));
    assert(value_module.is_string(line));
    return line;
}

//
// The history manager's canNavigateToPrevious method: whether an older
// history entry than the current index exists to move to, or a substring
// search can still be tried from the saved line.
//
pub fn history_can_previous_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    const history = node_tty.field(rt, holder, "history");
    const count = try node_shared.array_length(rt, history);
    const index = node_tty.field_number(rt, holder, "historyIndex");
    const held: f64 = @floatFromInt(count);
    return value_module.from_boolean(index + 1 < held or (index == -1 and count > 0));
}

//
// The history manager's navigateToPrevious method: moves to the older
// history entry the substring search names and gives it, or gives the saved
// line where the search finds no older entry.
//
pub fn history_previous_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    const line = try history_navigate(rt, holder, 1, argument(call, 0));
    assert(value_module.is_string(line));
    return line;
}

//
// The history manager's closeHandle method: no history file is open, so
// there is no handle to close.
//
pub fn history_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try manager_holder_of_this(rt, state, call.this);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Calls method `name` of `target` where it is a function, giving what it
// gives, and gives undefined where the target holds no such method, as the
// stream calls node's constructor and close make through a check first do.
// A null or undefined target throws reading the method, as node's does
// where it reads the method without a check.
//
pub fn call_optional_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    const method = try property_required(rt, target, name);
    if (!node_tty.is_function(method)) {
        return undefined_value;
    }
    return node_tty.call_value(rt, method, target, arguments);
}

//
// Hears an interface's input stream in node's order: an error listener, then
// for a line interface a data listener and an end listener, and for a
// terminal interface emitKeypressEvents, a keypress listener, an end
// listener, raw mode where the input gives setRawMode, and a resize listener
// on a terminal output. The input is resumed last either way. An input with
// no on method throws as node's constructor throws there, and an input with
// no resume method throws there too.
//
pub fn attach_input(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const input = node_tty.field(rt, holder, "input");
    const on = try property_required(rt, input, "on");
    if (!node_tty.is_function(on)) {
        return errors.throw_type_error(rt, "input.on is not a function");
    }
    const error_listener = node_tty.make_closure(
        rt,
        input_error_body,
        "onerror",
        1,
        state,
        holder,
    );
    node_tty.set_field(rt, holder, "errorListener", error_listener);
    _ = try node_tty.call_value(rt, on, input, &.{
        define.key_of(rt, "error"),
        error_listener,
    });
    if (node_tty.field_bool(rt, holder, "terminal")) {
        const interface = node_tty.field(rt, holder, "interface");
        try enable_keypress_events(rt, state, input, interface);
        const key_listener = node_tty.make_closure(
            rt,
            interface_keypress_body,
            "onkeypress",
            2,
            state,
            holder,
        );
        node_tty.set_field(rt, holder, "keyListener", key_listener);
        _ = try node_tty.call_method(rt, input, "on", &.{
            define.key_of(rt, "keypress"),
            key_listener,
        });
        const end_listener = node_tty.make_closure(
            rt,
            input_end_body,
            "ontermend",
            0,
            state,
            holder,
        );
        node_tty.set_field(rt, holder, "endListener", end_listener);
        _ = try node_tty.call_method(rt, input, "on", &.{
            define.key_of(rt, "end"),
            end_listener,
        });
        _ = try set_raw_mode(rt, holder, true_value);
        const output = node_tty.field(rt, holder, "output");
        if (value_module.is_object(output)) {
            const resize = node_tty.make_closure(
                rt,
                output_resize_body,
                "onresize",
                0,
                state,
                holder,
            );
            node_tty.set_field(rt, holder, "resizeListener", resize);
            _ = try call_optional_method(rt, output, "on", &.{
                define.key_of(rt, "resize"),
                resize,
            });
        }
    } else {
        const data_listener = node_tty.make_closure(
            rt,
            input_data_body,
            "ondata",
            1,
            state,
            holder,
        );
        node_tty.set_field(rt, holder, "dataListener", data_listener);
        _ = try node_tty.call_method(rt, input, "on", &.{
            define.key_of(rt, "data"),
            data_listener,
        });
        const end_listener = node_tty.make_closure(
            rt,
            input_end_body,
            "onend",
            0,
            state,
            holder,
        );
        node_tty.set_field(rt, holder, "endListener", end_listener);
        _ = try node_tty.call_method(rt, input, "on", &.{
            define.key_of(rt, "end"),
            end_listener,
        });
    }
    const resume_method = try property_required(rt, input, "resume");
    if (!node_tty.is_function(resume_method)) {
        return errors.throw_type_error(rt, "input.resume is not a function");
    }
    _ = try node_tty.call_value(rt, resume_method, input, &.{});
    assert(value_module.is_object(input) or node_tty.is_function(input));
}

//
// A terminal output's resize event: refreshes the line being edited, as
// node's resize listener does.
//
pub fn output_resize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    try sync_from_interface(rt, holder);
    if (!node_tty.field_bool(rt, holder, "closed")) {
        try refresh_line(rt, holder);
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Puts an interface's input in or out of raw mode where it gives
// setRawMode, giving whether it was in raw mode, as node's _setRawMode
// does. An input that is null or undefined throws reading isRaw.
//
pub fn set_raw_mode(rt: *Runtime, holder: Value, mode: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const input = node_tty.field(rt, holder, "input");
    const was = try property_required(rt, input, "isRaw");
    const set_raw = try property_required(rt, input, "setRawMode");
    if (node_tty.is_function(set_raw)) {
        _ = try node_tty.call_value(rt, set_raw, input, &.{mode});
        node_tty.set_field_bool(rt, holder, "rawModeSet", conversions.to_boolean(mode));
    }
    assert(was != value_module.empty_value);
    return was;
}

//
// Removes an interface's listeners from its input and output streams in
// node's close order: the input is paused, a terminal input is put out of
// raw mode, then the keypress or data listener, the error listener and the
// end listener come off, and a terminal output's resize listener comes off.
// The data listener emitKeypressEvents put on a terminal input stays, as
// node's does, so a later keypress listener can take the stream up again.
//
pub fn detach_input(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const input = node_tty.field(rt, holder, "input");
    _ = try call_optional_method(rt, input, "pause", &.{});
    if (node_tty.field_bool(rt, holder, "terminal")) {
        _ = try set_raw_mode(rt, holder, false_value);
    }
    const remove = try property_required(rt, input, "removeListener");
    if (node_tty.is_function(remove)) {
        var pairs = [_][2][]const u8{
            .{ "data", "dataListener" },
            .{ "error", "errorListener" },
            .{ "end", "endListener" },
        };
        if (node_tty.field_bool(rt, holder, "terminal")) {
            pairs[0] = .{ "keypress", "keyListener" };
        }
        for (pairs) |pair| {
            const listener = node_tty.field(rt, holder, pair[1]);
            if (node_tty.is_function(listener)) {
                _ = try node_tty.call_value(rt, remove, input, &.{
                    node_shared.text_value(rt, pair[0]),
                    listener,
                });
            }
        }
    }
    if (node_tty.field_bool(rt, holder, "terminal")) {
        const output = node_tty.field(rt, holder, "output");
        const resize = node_tty.field(rt, holder, "resizeListener");
        if (value_module.is_object(output) and node_tty.is_function(resize)) {
            _ = try call_optional_method(rt, output, "removeListener", &.{
                define.key_of(rt, "resize"),
                resize,
            });
        }
    }
    assert(value_module.is_object(holder));
}

//
// An input stream's error event: the interface emits it as its own error
// event, as node's interface does.
//
pub fn input_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const interface = node_tty.field(rt, holder, "interface");
    _ = try node_tty.call_method(rt, interface, "emit", &.{
        define.key_of(rt, "error"),
        argument(call, 0),
    });
    assert(value_module.is_object(interface));
    return undefined_value;
}

//
// An input stream's end event: a partial line is delivered as a last line,
// then the interface closes, as node's does.
//
pub fn input_end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    try finish_input(rt, holder);
    assert(node_tty.field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// Delivers a partial line an interface holds and closes it, for the end of
// its input. A line interface's decoder tail and line buffer go through the
// line splitter first, and a terminal interface's line being edited is
// delivered as a line event, as node's end handling does; a waiting question
// is not answered by the end of the input.
//
pub fn finish_input(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (node_tty.field_bool(rt, holder, "closed")) {
        return;
    }
    try sync_from_interface(rt, holder);
    if (node_tty.field_bool(rt, holder, "terminal")) {
        const line = node_tty.field(rt, holder, "line");
        if (value_module.is_string(line) and text_length(line) > 0) {
            try iterator_deliver(rt, holder, line);
            const interface = node_tty.field(rt, holder, "interface");
            _ = try node_tty.call_method(rt, interface, "emit", &.{
                define.key_of(rt, "line"),
                line,
            });
        }
    } else {
        const decoder = node_tty.field(rt, holder, "decoder");
        const tail = try node_tty.call_method(rt, decoder, "end", &.{});
        if (value_module.is_string(tail) and text_length(tail) > 0) {
            try normal_write_text(rt, holder, tail);
        }
        const buffer = node_tty.field(rt, holder, "lineBuffer");
        if (value_module.is_string(buffer) and text_length(buffer) > 0) {
            node_tty.set_field(rt, holder, "lineBuffer", node_shared.text_value(rt, ""));
            try on_line(rt, holder, buffer);
        }
    }
    try close_interface(rt, holder);
    assert(node_tty.field_bool(rt, holder, "closed"));
}

//
// An input stream's data event for a line interface: the chunk goes through
// the line splitter, as node's data listener gives it to _normalWrite.
//
pub fn input_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    try normal_write(rt, holder, argument(call, 0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Returns a chunk as text through the holder's StringDecoder, as node's
// _normalWrite and the keypress decoder decode input. A string chunk goes
// through the decoder too, which gives it back as it stands, and a chunk
// the decoder refuses throws as node's does.
//
pub fn chunk_text(rt: *Runtime, holder: Value, chunk: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const decoder = node_tty.field(rt, holder, "decoder");
    const text = try node_tty.call_method(rt, decoder, "write", &.{chunk});
    assert(value_module.is_string(text));
    return text;
}

//
// _normalWrite(chunk): decodes the chunk, swallows a line feed that follows
// a carriage return within crlfDelay, splits the text on carriage returns,
// line feeds and the unicode line and paragraph separators, delivers each
// complete line and keeps the partial line in the line buffer, in node's
// order. An undefined chunk does no work.
//
pub fn normal_write(rt: *Runtime, holder: Value, chunk: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (chunk == undefined_value) {
        return;
    }
    try sync_from_interface(rt, holder);
    const text = try chunk_text(rt, holder, chunk);
    try normal_write_text(rt, holder, text);
    assert(value_module.is_string(text));
}

//
// The line splitting of _normalWrite over text the decoder already gave, so
// the end of the input can give the decoder's tail through the same path.
//
pub fn normal_write_text(rt: *Runtime, holder: Value, given: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(given));
    var text = given;
    const saw_return_at = node_tty.field_number(rt, holder, "sawReturnAt");
    if (saw_return_at != 0) {
        const now = try date_now(rt);
        const delay = node_tty.field_number(rt, holder, "crlfDelay");
        if (now - saw_return_at <= delay) {
            if (text_length(text) > 0 and text_unit(rt, text, 0) == '\n') {
                text = text_slice(rt, text, 1, text_length(text));
            }
            node_tty.set_field_number(rt, holder, "sawReturnAt", 0);
        }
    }
    if (text_length(text) == 0) {
        return;
    }
    const lines = node_shared.make_array(rt);
    var start: u32 = 0;
    var index: u32 = 0;
    const length = text_length(text);
    var saw_ending = false;
    while (index < length) {
        const unit = text_unit(rt, text, index);
        if (unit == '\r' or unit == '\n' or unit == 0x2028 or unit == 0x2029) {
            saw_ending = true;
            const line = text_slice(rt, text, start, index);
            _ = try node_shared.array_push(rt, lines, line);
            index += 1;
            if (unit == '\r' and index < length and text_unit(rt, text, index) == '\n') {
                index += 1;
            }
            start = index;
        } else {
            index += 1;
        }
    }
    if (!saw_ending) {
        const buffer = node_tty.field(rt, holder, "lineBuffer");
        var held = text;
        if (value_module.is_string(buffer) and text_length(buffer) > 0) {
            held = try text_join(rt, buffer, text);
        }
        node_tty.set_field(rt, holder, "lineBuffer", held);
        return;
    }
    const rest = text_slice(rt, text, start, length);
    _ = try node_shared.array_push(rt, lines, rest);
    if (length > 0 and text_unit(rt, text, length - 1) == '\r') {
        node_tty.set_field_number(rt, holder, "sawReturnAt", try date_now(rt));
    } else {
        node_tty.set_field_number(rt, holder, "sawReturnAt", 0);
    }
    const buffer = node_tty.field(rt, holder, "lineBuffer");
    node_tty.set_field(rt, holder, "lineBuffer", rest);
    const count = try node_shared.array_length(rt, lines);
    var at: u64 = 0;
    while (at + 1 < count) : (at += 1) {
        var line = try node_shared.array_at(rt, lines, at);
        if (at == 0 and value_module.is_string(buffer) and text_length(buffer) > 0) {
            line = try text_join(rt, buffer, line);
        }
        try on_line(rt, holder, line);
        if (node_tty.field_bool(rt, holder, "closed")) {
            return;
        }
    }
    assert(value_module.is_object(lines));
}

//
// Feeds text to a line interface's splitter, as _normalWrite does with text
// a program's write gave it.
//
pub fn feed_text(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    try sync_from_interface(rt, holder);
    try normal_write_text(rt, holder, text);
    assert(value_module.is_string(text));
}

//
// _onLine(line): gives the line to a waiting question callback, restoring
// the prompt the question replaced first, or emits it as a line event, as
// node's does. The async iterator hears line events only, as node's
// iterator does by listening for them, so a line that answers a question
// does not reach it.
//
pub fn on_line(rt: *Runtime, holder: Value, line: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    const callback = node_tty.field(rt, holder, "questionCallback");
    if (node_tty.is_function(callback)) {
        node_tty.set_field(rt, holder, "questionCallback", null_value);
        node_tty.set_field(rt, holder, "questionResolve", undefined_value);
        node_tty.set_field(rt, holder, "questionReject", undefined_value);
        const old_prompt = node_tty.field(rt, holder, "oldPrompt");
        node_tty.set_field(rt, holder, "prompt", old_prompt);
        const interface = node_tty.field(rt, holder, "interface");
        _ = try node_tty.call_value(rt, callback, interface, &.{line});
        return;
    }
    try iterator_deliver(rt, holder, line);
    const interface = node_tty.field(rt, holder, "interface");
    _ = try node_tty.call_method(rt, interface, "emit", &.{
        define.key_of(rt, "line"),
        line,
    });
    assert(value_module.is_object(interface));
}

//
// Delivers one complete line as _onLine does, for the paths that complete a
// line outside the terminal submit path, which adds history first itself.
//
pub fn deliver_line(rt: *Runtime, holder: Value, line: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    try on_line(rt, holder, line);
    assert(value_module.is_string(line));
}

//
// Adds a line to an interface's history list in place, newest first, cut to
// its historySize, and emits a history event with the list, as node's
// history manager does. An empty line adds no entry and emits no event, a
// line the same as the newest entry adds no entry and still emits, and a
// historySize of zero keeps no entries. With removeHistoryDuplicates, older
// copies of the line go too. The list a program supplied is the list that
// changes, as node keeps it by reference.
//
pub fn add_history(rt: *Runtime, holder: Value, line: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    if (text_length(line) == 0) {
        return;
    }
    const size = node_tty.field_number(rt, holder, "historySize");
    if (size == 0) {
        return;
    }
    const history = node_tty.field(rt, holder, "history");
    if (!value_module.is_object(history)) {
        return;
    }
    var count = try node_shared.array_length(rt, history);
    if (count > 0) {
        const newest = try node_shared.array_at(rt, history, 0);
        if (value_module.is_string(newest) and string.equals(rt, newest, line)) {
            node_tty.set_field_number(rt, holder, "historyIndex", -1);
            try emit_history(rt, holder);
            return;
        }
    }
    if (node_tty.field_bool(rt, holder, "removeHistoryDuplicates")) {
        var index = count;
        while (index > 0) {
            index -= 1;
            const entry = try node_shared.array_at(rt, history, index);
            if (value_module.is_string(entry) and string.equals(rt, entry, line)) {
                _ = try node_shared.array_remove_at(rt, history, index);
            }
        }
        count = try node_shared.array_length(rt, history);
    }
    _ = try node_shared.array_push(rt, history, line);
    var at = count;
    while (at > 0) {
        const entry = try node_shared.array_at(rt, history, at - 1);
        try node_shared.array_set(rt, history, at, entry);
        at -= 1;
    }
    try node_shared.array_set(rt, history, 0, line);
    while (@as(f64, @floatFromInt(try node_shared.array_length(rt, history))) > size) {
        const held = try node_shared.array_length(rt, history);
        _ = try node_shared.array_remove_at(rt, history, held - 1);
    }
    node_tty.set_field_number(rt, holder, "historyIndex", -1);
    try emit_history(rt, holder);
    assert(value_module.is_object(history));
}

//
// Emits a history event with the interface's history list.
//
pub fn emit_history(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const interface = node_tty.field(rt, holder, "interface");
    if (!value_module.is_object(interface)) {
        return;
    }
    const history = node_tty.field(rt, holder, "history");
    _ = try node_tty.call_method(rt, interface, "emit", &.{
        define.key_of(rt, "history"),
        history,
    });
    assert(value_module.is_object(interface));
}

//
// Returns whether history entry `entry` starts with the substring search
// text `search`, as node's substring history search matches entries.
//
pub fn history_entry_matches(rt: *Runtime, entry: Value, search: Value) bool {
    assert(value_module.is_string(search));
    if (!value_module.is_string(entry)) {
        return false;
    }
    if (text_length(entry) < text_length(search)) {
        return false;
    }
    const head = text_slice(rt, entry, 0, text_length(search));
    return string.equals(rt, head, search);
}

//
// Moves an interface's history index by `step`, one towards older entries
// for a positive step and one towards newer for a negative step, under the
// substring search `given` or the holder's search where `given` is no
// string, saving the line being edited at the newest place, and gives the
// line the move lands on. A search that finds no older entry leaves the
// index at the history length and gives the saved line, as node's does, so
// the next newer move gives the saved line again at index -1.
//
pub fn history_navigate(
    rt: *Runtime,
    holder: Value,
    step: i32,
    given: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    assert(step == 1 or step == -1);
    var search = given;
    if (!value_module.is_string(search)) {
        search = node_tty.field(rt, holder, "substringSearch");
    }
    const history = node_tty.field(rt, holder, "history");
    const count = try node_shared.array_length(rt, history);
    const index = node_tty.field_number(rt, holder, "historyIndex");
    if (index == -1 and step > 0) {
        const line = node_tty.field(rt, holder, "line");
        node_tty.set_field(rt, holder, "savedLine", line);
    }
    if (value_module.is_string(search)) {
        if (step > 0) {
            var at: u64 = 0;
            if (index >= 0) {
                at = @intFromFloat(index + 1);
            }
            while (at < count) : (at += 1) {
                const entry = try node_shared.array_at(rt, history, at);
                if (history_entry_matches(rt, entry, search)) {
                    node_tty.set_field_number(rt, holder, "historyIndex", @floatFromInt(at));
                    return entry;
                }
            }
            node_tty.set_field_number(rt, holder, "historyIndex", @floatFromInt(count));
            const saved = node_tty.field(rt, holder, "savedLine");
            assert(value_module.is_string(saved));
            return saved;
        }
        var at = index;
        while (at > 0) {
            at -= 1;
            const entry = try node_shared.array_at(rt, history, @intFromFloat(at));
            if (history_entry_matches(rt, entry, search)) {
                node_tty.set_field_number(rt, holder, "historyIndex", at);
                return entry;
            }
        }
        node_tty.set_field_number(rt, holder, "historyIndex", -1);
        const saved = node_tty.field(rt, holder, "savedLine");
        assert(value_module.is_string(saved));
        return saved;
    }
    var next = index + @as(f64, @floatFromInt(step));
    const held_count: f64 = @floatFromInt(count);
    if (next >= held_count) {
        next = held_count - 1;
    }
    if (next < -1) {
        next = -1;
    }
    node_tty.set_field_number(rt, holder, "historyIndex", next);
    if (next == -1) {
        const saved = node_tty.field(rt, holder, "savedLine");
        assert(value_module.is_string(saved));
        return saved;
    }
    const entry = try node_shared.array_at(rt, history, @intFromFloat(next));
    if (value_module.is_string(entry)) {
        return entry;
    }
    return node_shared.text_value(rt, "");
}

//
// Moves an interface's history index by `step` with no substring search and
// gives the line the move lands on.
//
pub fn history_move(rt: *Runtime, holder: Value, step: i32) Thrown!Value {
    assert(value_module.is_object(holder));
    assert(step == 1 or step == -1);
    const line = try history_navigate(rt, holder, step, null_value);
    assert(value_module.is_string(line));
    return line;
}

//
// Gives a line to an interface's async iterator: to the oldest waiting
// next() call when one waits, and otherwise to its queue. Where a throw
// error waits, the line goes to the queue behind it, as node's iterator
// gives the error to the next call first. A line before the iterator was
// made does not reach it, as node's iterator hears line events from when
// it is made.
//
pub fn iterator_deliver(rt: *Runtime, holder: Value, line: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    if (!node_tty.field_bool(rt, holder, "iteratorCreated")) {
        return;
    }
    if (node_tty.field_bool(rt, holder, "iteratorDone")) {
        return;
    }
    const waiters = node_tty.field(rt, holder, "iteratorWaiters");
    const waiting = try node_shared.array_length(rt, waiters);
    const error_waiting = node_tty.field(rt, holder, "iteratorError");
    if (waiting > 0 and error_waiting == undefined_value) {
        const resolve = try node_shared.array_remove_at(rt, waiters, 0);
        const rejecters = node_tty.field(rt, holder, "iteratorRejecters");
        if (try node_shared.array_length(rt, rejecters) > 0) {
            _ = try node_shared.array_remove_at(rt, rejecters, 0);
        }
        const result = try iterator_result(rt, line, false);
        _ = try node_tty.call_value(rt, resolve, undefined_value, &.{result});
        return;
    }
    const queue = node_tty.field(rt, holder, "iteratorQueue");
    _ = try node_shared.array_push(rt, queue, line);
    assert(value_module.is_object(queue));
}

//
// Makes an async iterator result object holding `value` and `done`.
//
pub fn iterator_result(rt: *Runtime, value: Value, done: bool) Thrown!Value {
    assert(value != value_module.empty_value);
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "value", value);
    try node_shared.set_property(rt, made, "done", value_module.from_boolean(done));
    assert(value_module.is_object(made));
    return made;
}

//
// Ends an interface's async iterator: waiting next() calls give a done
// result and later ones do too, unless a throw error waits for the next
// call, which takes the error first.
//
pub fn iterator_finish(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!node_tty.field_bool(rt, holder, "iteratorCreated")) {
        return;
    }
    node_tty.set_field_bool(rt, holder, "iteratorDone", true);
    const waiters = node_tty.field(rt, holder, "iteratorWaiters");
    const rejecters = node_tty.field(rt, holder, "iteratorRejecters");
    while (try node_shared.array_length(rt, waiters) > 0) {
        const resolve = try node_shared.array_remove_at(rt, waiters, 0);
        var reject = undefined_value;
        if (try node_shared.array_length(rt, rejecters) > 0) {
            reject = try node_shared.array_remove_at(rt, rejecters, 0);
        }
        const error_waiting = node_tty.field(rt, holder, "iteratorError");
        if (error_waiting != undefined_value and node_tty.is_function(reject)) {
            node_tty.set_field(rt, holder, "iteratorError", undefined_value);
            _ = try node_tty.call_value(rt, reject, undefined_value, &.{error_waiting});
        } else {
            const result = try iterator_result(rt, undefined_value, true);
            _ = try node_tty.call_value(rt, resolve, undefined_value, &.{result});
        }
    }
    assert(node_tty.field_bool(rt, holder, "iteratorDone"));
}

//
// Symbol.asyncIterator(): the async iterator over the interface's lines,
// made on first use and given again after, with next, return and throw
// methods and a Symbol.asyncIterator method giving itself, as node's
// interface gives. The watermark symbol node's iterator also holds is not
// reproduced here.
//
pub fn async_iterator_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    const held = node_tty.field(rt, holder, "iterator");
    if (value_module.is_object(held)) {
        return held;
    }
    const iterator = object.create_plain_object(rt);
    node_tty.set_field_bool(rt, holder, "iteratorCreated", true);
    node_tty.set_field(rt, holder, "iterator", iterator);
    const async_prototype = runtime_state.intrinsic(rt, .async_iterator_prototype);
    _ = object.set_prototype_of(rt, iterator, async_prototype) catch {
        _ = node_tty.take_exception(rt);
    };
    const next = node_tty.make_closure(rt, iterator_next_body, "next", 0, state, holder);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const return_method = node_tty.make_closure(
        rt,
        iterator_return_body,
        "return",
        0,
        state,
        holder,
    );
    node_shared.define_data(rt, iterator, "return", return_method, attribute.default_data);
    const throw_method = node_tty.make_closure(rt, iterator_throw_body, "throw", 1, state, holder);
    node_shared.define_data(rt, iterator, "throw", throw_method, attribute.default_data);
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "iterator", iterator);
    const self_method = node_tty.make_closure(
        rt,
        iterator_self_body,
        "[Symbol.asyncIterator]",
        0,
        state,
        record,
    );
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(
        rt,
        iterator,
        key,
        self_method,
        attribute.default_data,
    );
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// An async iterator's Symbol.asyncIterator method: the iterator itself.
//
pub fn iterator_self_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const iterator = node_tty.field(rt, record, "iterator");
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// An async iterator's next(): a promise for the next line, rejected with a
// waiting throw error where one waits, from the queue where a line waits
// there, a done result where the interface has closed, and a promise the
// next line settles otherwise, as node's iterator gives.
//
pub fn iterator_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const error_waiting = node_tty.field(rt, holder, "iteratorError");
    if (error_waiting != undefined_value) {
        node_tty.set_field(rt, holder, "iteratorError", undefined_value);
        return promise_rejected(rt, error_waiting);
    }
    const queue = node_tty.field(rt, holder, "iteratorQueue");
    if (try node_shared.array_length(rt, queue) > 0) {
        const line = try node_shared.array_remove_at(rt, queue, 0);
        const result = try iterator_result(rt, line, false);
        return promise_resolved(rt, result);
    }
    if (node_tty.field_bool(rt, holder, "iteratorDone")) {
        const result = try iterator_result(rt, undefined_value, true);
        return promise_resolved(rt, result);
    }
    const capability = try make_promise_capability(rt);
    const waiters = node_tty.field(rt, holder, "iteratorWaiters");
    _ = try node_shared.array_push(rt, waiters, capability.resolve);
    const rejecters = node_tty.field(rt, holder, "iteratorRejecters");
    _ = try node_shared.array_push(rt, rejecters, capability.reject);
    assert(value_module.is_object(capability.promise));
    return capability.promise;
}

//
// An async iterator's return(): closes the interface and gives a promise for
// a done result, as node's iterator does, whatever value it was given.
//
pub fn iterator_return_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    try close_interface(rt, holder);
    const result = try iterator_result(rt, undefined_value, true);
    const made = try promise_resolved(rt, result);
    assert(value_module.is_object(made));
    return made;
}

//
// An async iterator's throw(error): ends the iterator, records the error
// for the next next() call to reject with and gives undefined, as node's
// iterator does; later next() calls give a done result. A waiting next()
// call rejects with it at once.
//
pub fn iterator_throw_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const error_value = argument(call, 0);
    node_tty.set_field_bool(rt, holder, "iteratorDone", true);
    node_tty.set_field(rt, holder, "iteratorQueue", node_shared.make_array(rt));
    const waiters = node_tty.field(rt, holder, "iteratorWaiters");
    const rejecters = node_tty.field(rt, holder, "iteratorRejecters");
    if (try node_shared.array_length(rt, waiters) > 0 and
        try node_shared.array_length(rt, rejecters) > 0)
    {
        _ = try node_shared.array_remove_at(rt, waiters, 0);
        const reject = try node_shared.array_remove_at(rt, rejecters, 0);
        _ = try node_tty.call_value(rt, reject, undefined_value, &.{error_value});
        return undefined_value;
    }
    node_tty.set_field(rt, holder, "iteratorError", error_value);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Makes a promise with its resolve and reject functions, for a question, an
// iterator next call or a Readline commit to settle later.
//
pub fn make_promise_capability(rt: *Runtime) Thrown!promise.Capability {
    const made = promise.create_intrinsic_promise(rt);
    const resolving = promise.create_resolving_functions(rt, made);
    assert(value_module.is_object(made));
    assert(object.is_callable(resolving[0]));
    return .{
        .promise = made,
        .resolve = resolving[0],
        .reject = resolving[1],
    };
}

//
// Returns the global Promise constructor.
//
pub fn promise_constructor(rt: *Runtime) Thrown!Value {
    const constructor = try node_shared.read_global(rt, "Promise");
    assert(object.is_callable(constructor));
    return constructor;
}

//
// Returns a promise resolved with `value`, through Promise.resolve.
//
pub fn promise_resolved(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    const constructor = try promise_constructor(rt);
    const made = try node_tty.call_method(rt, constructor, "resolve", &.{value});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise rejected with `reason`, through Promise.reject.
//
pub fn promise_rejected(rt: *Runtime, reason: Value) Thrown!Value {
    assert(reason != value_module.empty_value);
    const constructor = try promise_constructor(rt);
    const made = try node_tty.call_method(rt, constructor, "reject", &.{reason});
    assert(value_module.is_object(made));
    return made;
}

//
// Symbol.dispose(): closes the interface.
//
pub fn dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try close_interface(rt, holder);
    assert(node_tty.field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// columns: the output's columns where they are truthy, and Infinity where
// the output is null or undefined or its columns are falsy, as node's
// getter gives by reading output?.columns and falling back on falsy. A
// string columns value is given back as the string it is.
//
pub fn columns_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const columns = try columns_value(rt, holder);
    assert(columns != value_module.empty_value);
    return columns;
}

//
// Returns an interface's columns value as its columns getter gives it, for
// the display position work that reads this.columns in node.
//
pub fn columns_value(rt: *Runtime, holder: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const output = node_tty.field(rt, holder, "output");
    const columns = try node_tty.optional_property(rt, output, "columns");
    if (conversions.to_boolean(columns)) {
        return columns;
    }
    return value_module.from_number(std.math.inf(f64));
}

//
// Returns an interface's columns as a number for display arithmetic, where
// a truthy non-number columns value converts as JavaScript arithmetic
// converts it and a falsy one is Infinity, as node's getter gives.
//
pub fn columns_number(rt: *Runtime, holder: Value) Thrown!f64 {
    assert(value_module.is_object(holder));
    const columns = try columns_value(rt, holder);
    const held = try conversions.to_number(rt, columns);
    assert(!std.math.isNan(held) or held != held);
    return held;
}

//
// setPrompt(prompt): stores the prompt as it was given, as node's does, so
// getPrompt gives the same value back and a non-string prompt throws only
// where it is written.
//
pub fn set_prompt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    node_tty.set_field(rt, holder, "prompt", argument(call, 0));
    assert(node_tty.field(rt, holder, "prompt") == argument(call, 0));
    return undefined_value;
}

//
// getPrompt(): the prompt as it was given to the constructor, setPrompt or
// a question.
//
pub fn get_prompt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    const prompt = node_tty.field(rt, holder, "prompt");
    assert(prompt != value_module.empty_value);
    return prompt;
}

//
// prompt(preserveCursor): writes the prompt, refreshing the line being
// edited for a terminal interface with the cursor put back at the start
// unless preserveCursor is truthy, and writing the prompt alone otherwise,
// as node's prompt does. A closed interface throws ERR_USE_AFTER_CLOSE.
//
pub fn prompt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    if (node_tty.field_bool(rt, holder, "closed")) {
        return throw_use_after_close(rt);
    }
    try write_prompt(rt, holder, conversions.to_boolean(argument(call, 0)));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Writes an interface's prompt as prompt() does: a dumb terminal interface
// writes the prompt alone, a terminal interface refreshes its line, and a
// line interface writes the prompt through _writeToOutput, which validates
// it as a string. Where preserveCursor is not set a terminal cursor goes
// back to the start of the line first, as node's prompt does.
//
pub fn write_prompt(rt: *Runtime, holder: Value, preserve_cursor: bool) Thrown!void {
    assert(value_module.is_object(holder));
    if (node_tty.field_bool(rt, holder, "terminal") and
        !node_tty.field_bool(rt, holder, "dumb"))
    {
        if (!preserve_cursor) {
            node_tty.set_field_number(rt, holder, "cursor", 0);
            try publish_to_interface(rt, holder);
        }
        try refresh_line(rt, holder);
        return;
    }
    const prompt = node_tty.field(rt, holder, "prompt");
    try write_to_output(rt, holder, prompt);
    assert(value_module.is_object(holder));
}

//
// _writeToOutput(stringToWrite): validates the value as a string, throwing
// ERR_INVALID_ARG_TYPE naming stringToWrite where it is not, and writes it
// to the output with one argument where the output is neither null nor
// undefined, as node's does. A primitive output throws reading its write
// method, as node's does.
//
pub fn write_to_output(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!value_module.is_string(text)) {
        const state = node_tty.field(rt, holder, "state");
        const expected = node_shared.text_value(rt, "string");
        return node_tty.throw_invalid_arg_type(rt, state, "stringToWrite", expected, text);
    }
    const output = node_tty.field(rt, holder, "output");
    if (output == null_value or output == undefined_value) {
        return;
    }
    const write = try property_required(rt, output, "write");
    if (!node_tty.is_function(write)) {
        return errors.throw_type_error(rt, "this.output.write is not a function");
    }
    _ = try node_tty.call_value(rt, write, output, &.{text});
    assert(value_module.is_string(text));
}

//
// Writes text to an interface's output through _writeToOutput.
//
pub fn write_output(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    try write_to_output(rt, holder, text);
    assert(value_module.is_string(text));
}

//
// Returns the text of a prompt and line joined as node's refresh and cursor
// position join them, where a non-string prompt converts as the addition in
// node converts it and throws there where it cannot.
//
pub fn prompt_and_line(rt: *Runtime, holder: Value, line: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    const prompt = node_tty.field(rt, holder, "prompt");
    const joined = try operators.add(rt, prompt, line);
    if (!value_module.is_string(joined)) {
        return conversions.to_string(rt, joined);
    }
    assert(value_module.is_string(joined));
    return joined;
}

//
// Returns the colourised line text node's refresh writes: the colorize
// function called with the line where one was given, and the line itself
// where none was, as node's optional call gives. A truthy non-function
// colorize throws as node's call of it does, and a non-string result
// converts as the addition to the prompt converts it.
//
pub fn colorized_line(rt: *Runtime, holder: Value, line: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    const colorize = node_tty.field(rt, holder, "colorize");
    if (colorize == undefined_value or colorize == null_value) {
        return line;
    }
    if (!node_tty.is_function(colorize)) {
        return errors.throw_type_error(rt, "this[kColorize] is not a function");
    }
    const interface = node_tty.field(rt, holder, "interface");
    const made = try node_tty.call_value(rt, colorize, interface, &.{line});
    if (made == undefined_value or made == null_value) {
        return line;
    }
    if (!value_module.is_string(made)) {
        return conversions.to_string(rt, made);
    }
    assert(value_module.is_string(made));
    return made;
}

//
// One display position: the column and row a text ends at on a terminal of
// the interface's columns, as node's _getDisplayPos gives.
//
pub const DisplayPos = struct {
    //
    // The column the text ends at, from zero.
    //
    cols: f64,

    //
    // The row the text ends at, from zero.
    //
    rows: f64,
};

//
// Returns whether the code point is a combining mark or other zero-width
// character node's string width counts as no columns, for the common ranges
// terminal text carries. Marks outside these ranges count one column here
// where node counts none, which is a difference this module reports.
//
pub fn code_point_zero_width(point: u32) bool {
    if (point == 0x200b or point == 0x200d or point == 0xfeff) {
        return true;
    }
    if (point >= 0x0300 and point <= 0x036f) {
        return true;
    }
    if (point >= 0x0483 and point <= 0x0489) {
        return true;
    }
    if (point >= 0x0591 and point <= 0x05bd) {
        return true;
    }
    if (point >= 0x0610 and point <= 0x061a) {
        return true;
    }
    if (point >= 0x064b and point <= 0x065f) {
        return true;
    }
    if (point >= 0x0670 and point <= 0x0670) {
        return true;
    }
    if (point >= 0x06d6 and point <= 0x06dc) {
        return true;
    }
    if (point >= 0x0e31 and point <= 0x0e3a) {
        return true;
    }
    if (point >= 0x0e47 and point <= 0x0e4e) {
        return true;
    }
    if (point >= 0x1ab0 and point <= 0x1aff) {
        return true;
    }
    if (point >= 0x1dc0 and point <= 0x1dff) {
        return true;
    }
    if (point >= 0x20d0 and point <= 0x20ff) {
        return true;
    }
    if (point >= 0x3099 and point <= 0x309a) {
        return true;
    }
    if (point >= 0xfe00 and point <= 0xfe0f) {
        return true;
    }
    if (point >= 0xfe20 and point <= 0xfe2f) {
        return true;
    }
    return false;
}

//
// Returns whether the code point is a wide character node's string width
// counts as two columns, for the East Asian wide and fullwidth ranges and
// the emoji ranges terminal text carries. Characters outside these ranges
// count one column here where node may count two, which is a difference
// this module reports.
//
pub fn code_point_wide(point: u32) bool {
    if (point >= 0x1100 and point <= 0x115f) {
        return true;
    }
    if (point >= 0x2e80 and point <= 0x303e) {
        return true;
    }
    if (point >= 0x3040 and point <= 0xa4cf) {
        return true;
    }
    if (point >= 0xac00 and point <= 0xd7a3) {
        return true;
    }
    if (point >= 0xf900 and point <= 0xfaff) {
        return true;
    }
    if (point >= 0xfe30 and point <= 0xfe4f) {
        return true;
    }
    if (point >= 0xff00 and point <= 0xff60) {
        return true;
    }
    if (point >= 0xffe0 and point <= 0xffe6) {
        return true;
    }
    if (point >= 0x1f300 and point <= 0x1f64f) {
        return true;
    }
    if (point >= 0x1f900 and point <= 0x1f9ff) {
        return true;
    }
    if (point >= 0x20000 and point <= 0x2fffd) {
        return true;
    }
    if (point >= 0x30000 and point <= 0x3fffd) {
        return true;
    }
    return false;
}

//
// Returns the code point at unit index `index` of text `value` and how many
// units it takes, as iterating the string in node gives it. A lone surrogate
// is its own code point of one unit.
//
pub fn code_point_at(rt: *Runtime, value: Value, index: u32) struct { point: u32, units: u32 } {
    assert(value_module.is_string(value));
    assert(index < text_length(value));
    const unit = text_unit(rt, value, index);
    if (unit >= 0xd800 and unit <= 0xdbff and index + 1 < text_length(value)) {
        const next = text_unit(rt, value, index + 1);
        if (next >= 0xdc00 and next <= 0xdfff) {
            const high: u32 = unit - 0xd800;
            const low: u32 = next - 0xdc00;
            return .{
                .point = 0x10000 + high * 0x400 + low,
                .units = 2,
            };
        }
    }
    return .{
        .point = unit,
        .units = 1,
    };
}

//
// Returns how many units the character before unit index `cursor` of text
// `value` takes, as node's charLengthLeft gives, or zero at the start.
//
pub fn char_length_left(rt: *Runtime, value: Value, cursor: u32) u32 {
    assert(value_module.is_string(value));
    if (cursor == 0) {
        return 0;
    }
    if (cursor >= 2) {
        const before = text_unit(rt, value, cursor - 1);
        const earlier = text_unit(rt, value, cursor - 2);
        if (before >= 0xdc00 and before <= 0xdfff and earlier >= 0xd800 and earlier <= 0xdbff) {
            return 2;
        }
    }
    return 1;
}

//
// Returns how many units the character at unit index `cursor` of text
// `value` takes, as node's charLengthAt gives, or zero at the end.
//
pub fn char_length_at(rt: *Runtime, value: Value, cursor: u32) u32 {
    assert(value_module.is_string(value));
    if (cursor >= text_length(value)) {
        return 0;
    }
    const held = code_point_at(rt, value, cursor);
    assert(held.units == 1 or held.units == 2);
    return held.units;
}

//
// Returns the index past a VT control sequence starting at unit index
// `index` of text `value`, where the unit is ESC, or the index itself where
// no sequence node strips starts there. CSI, OSC and the other escape
// sequences stripVTControlCharacters removes are recognised by their
// introducer and final bytes.
//
pub fn vt_sequence_end(rt: *Runtime, value: Value, index: u32) u32 {
    assert(text_unit(rt, value, index) == 0x1b);
    const length = text_length(value);
    if (index + 1 >= length) {
        return index;
    }
    const second = text_unit(rt, value, index + 1);
    if (second == '[') {
        var at = index + 2;
        while (at < length) {
            const unit = text_unit(rt, value, at);
            at += 1;
            if (unit >= 0x40 and unit <= 0x7e) {
                return at;
            }
        }
        return length;
    }
    if (second == ']' or second == 'P' or second == 'X' or second == '^' or second == '_') {
        var at = index + 2;
        while (at < length) {
            const unit = text_unit(rt, value, at);
            if (unit == 0x07) {
                return at + 1;
            }
            if (unit == 0x1b and at + 1 < length and text_unit(rt, value, at + 1) == '\\') {
                return at + 2;
            }
            at += 1;
        }
        return length;
    }
    if (second >= 0x20 and second <= 0x2f) {
        var at = index + 1;
        while (at < length) {
            const unit = text_unit(rt, value, at);
            at += 1;
            if (unit >= 0x30 and unit <= 0x7e) {
                return at;
            }
        }
        return length;
    }
    if (second >= 0x30 and second <= 0x7e) {
        return index + 2;
    }
    return index;
}

//
// _getDisplayPos(text): the column and row `text` ends at, with VT control
// sequences stripped, tabs advancing to the next tab stop, wide characters
// counting two columns and wrapping at the interface's columns, as node's
// does. A line feed starts a new row even at no columns or infinite
// columns, and a wide character that would end on the last column wraps
// first, as node's arithmetic gives.
//
pub fn display_pos(rt: *Runtime, holder: Value, text: Value) Thrown!DisplayPos {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    const columns = try columns_number(rt, holder);
    const tab_size = node_tty.field_number(rt, holder, "tabSize");
    var offset: f64 = 0;
    var rows: f64 = 0;
    var index: u32 = 0;
    const length = text_length(text);
    while (index < length) {
        const unit = text_unit(rt, text, index);
        if (unit == 0x1b) {
            const end = vt_sequence_end(rt, text, index);
            if (end > index) {
                index = end;
                continue;
            }
        }
        const held = code_point_at(rt, text, index);
        index += held.units;
        if (held.point == '\n') {
            var added = @ceil(offset / columns);
            if (added == 0 or std.math.isNan(added)) {
                added = 1;
            }
            rows += added;
            offset = 0;
            if (node_tty.field_bool(rt, holder, "isMultiline")) {
                offset = 1;
            }
            continue;
        }
        if (held.point == '\t') {
            offset += tab_size - @mod(offset, tab_size);
            continue;
        }
        if (held.point < 0x20 or (held.point >= 0x7f and held.point < 0xa0)) {
            continue;
        }
        if (code_point_zero_width(held.point)) {
            continue;
        }
        if (code_point_wide(held.point)) {
            if (@mod(offset + 1, columns) == 0) {
                offset += 1;
            }
            offset += 2;
        } else {
            offset += 1;
        }
    }
    var cols = @mod(offset, columns);
    if (std.math.isNan(cols)) {
        cols = offset;
    }
    if (std.math.isInf(columns)) {
        cols = offset;
    }
    var held_rows = rows;
    if (!std.math.isInf(columns) and columns != 0) {
        held_rows += (offset - cols) / columns;
    }
    assert(cols >= 0);
    return .{
        .cols = cols,
        .rows = held_rows,
    };
}

//
// getCursorPos(): the display position of the prompt and the line up to the
// cursor, as node's does, for a terminal and a line interface alike.
//
pub fn cursor_pos(rt: *Runtime, holder: Value) Thrown!DisplayPos {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    var cursor: u32 = 0;
    const held_cursor = node_tty.field_number(rt, holder, "cursor");
    if (held_cursor > 0) {
        cursor = @intFromFloat(@min(held_cursor, @as(f64, @floatFromInt(text_length(line)))));
    }
    const before = text_slice(rt, line, 0, cursor);
    const text = try prompt_and_line(rt, holder, before);
    const pos = try display_pos(rt, holder, text);
    assert(pos.cols >= 0);
    return pos;
}

//
// _refreshLine(): writes the prompt and line being edited afresh in node's
// order and as node's separate writes: up over the rows the last refresh
// left, cursor to the first column, clear to the end of the screen, the
// prompt and colourised line, a space where the line ends exactly at a
// wrap, the cursor back to its column, and up over any rows past it. The
// cursor writes carry an undefined callback, as node's cursor functions
// write them.
//
pub fn refresh_line(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try sync_from_interface(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    const whole = try prompt_and_line(rt, holder, line);
    const line_pos = try display_pos(rt, holder, whole);
    const cursor_position = try cursor_pos(rt, holder);
    const state = node_tty.field(rt, holder, "state");
    const output = node_tty.field(rt, holder, "output");
    const prev_rows = node_tty.field_number(rt, holder, "prevRows");
    if (prev_rows > 0) {
        _ = try node_tty.move_cursor_stream(
            rt,
            state,
            output,
            value_module.from_number(0),
            value_module.from_number(-prev_rows),
            undefined_value,
        );
    }
    _ = try node_tty.cursor_to_stream(
        rt,
        state,
        output,
        value_module.from_number(0),
        undefined_value,
        undefined_value,
    );
    _ = try node_tty.clear_screen_down_stream(rt, state, output, undefined_value);
    if (node_tty.field_bool(rt, holder, "isMultiline")) {
        var start: u32 = 0;
        var first = true;
        while (true) {
            var end = start;
            while (end < text_length(line) and text_unit(rt, line, end) != '\n') {
                end += 1;
            }
            const part = text_slice(rt, line, start, end);
            const coloured = try colorized_line(rt, holder, part);
            var text = coloured;
            if (first) {
                text = try prompt_and_line(rt, holder, coloured);
            } else {
                text = try text_join(rt, node_shared.text_value(rt, "\n|"), coloured);
            }
            try write_to_output(rt, holder, text);
            first = false;
            if (end >= text_length(line)) {
                break;
            }
            start = end + 1;
        }
    } else {
        const coloured = try colorized_line(rt, holder, line);
        const text = try prompt_and_line(rt, holder, coloured);
        try write_to_output(rt, holder, text);
    }
    if (line_pos.cols == 0) {
        try write_to_output(rt, holder, node_shared.text_value(rt, " "));
    }
    _ = try node_tty.cursor_to_stream(
        rt,
        state,
        output,
        value_module.from_number(cursor_position.cols),
        undefined_value,
        undefined_value,
    );
    const diff = line_pos.rows - cursor_position.rows;
    if (diff > 0) {
        _ = try node_tty.move_cursor_stream(
            rt,
            state,
            output,
            value_module.from_number(0),
            value_module.from_number(-diff),
            undefined_value,
        );
    }
    node_tty.set_field_number(rt, holder, "prevRows", cursor_position.rows);
    const interface = node_tty.field(rt, holder, "interface");
    if (value_module.is_object(interface)) {
        try node_shared.set_property(
            rt,
            interface,
            "prevRows",
            value_module.from_number(cursor_position.rows),
        );
    }
    assert(line_pos.cols >= 0);
}

//
// Sets the line being edited and its cursor on the holder and publishes
// them to the interface, as node's assignments to this.line and this.cursor
// do.
//
pub fn set_line(rt: *Runtime, holder: Value, line: Value, cursor: f64) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(line));
    node_tty.set_field(rt, holder, "line", line);
    node_tty.set_field_number(rt, holder, "cursor", cursor);
    try publish_to_interface(rt, holder);
    assert(node_tty.field_number(rt, holder, "cursor") == cursor);
}

//
// close(): closes the interface, as node's close does. Closing a closed
// interface does no work and gives undefined.
//
pub fn close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try close_interface(rt, holder);
    assert(node_tty.field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// Closes an interface in node's order: the pause event where it was not
// paused, the input paused and its listeners taken off and a terminal input
// put out of raw mode, the async iterator ended, and the close event. A
// waiting question is left waiting, as node's close leaves it, so a
// promises question neither resolves nor rejects on close.
//
pub fn close_interface(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (node_tty.field_bool(rt, holder, "closed")) {
        return;
    }
    try sync_from_interface(rt, holder);
    node_tty.set_field_bool(rt, holder, "closed", true);
    const interface = node_tty.field(rt, holder, "interface");
    if (!node_tty.field_bool(rt, holder, "paused")) {
        node_tty.set_field_bool(rt, holder, "paused", true);
        if (value_module.is_object(interface)) {
            try node_shared.set_property(rt, interface, "paused", true_value);
            _ = try node_tty.call_method(rt, interface, "emit", &.{
                define.key_of(rt, "pause"),
            });
        }
    }
    try detach_input(rt, holder);
    try iterator_finish(rt, holder);
    if (value_module.is_object(interface)) {
        _ = try node_tty.call_method(rt, interface, "emit", &.{
            define.key_of(rt, "close"),
        });
    }
    assert(node_tty.field_bool(rt, holder, "closed"));
}

//
// pause(): pauses the input stream and emits pause synchronously, giving
// the interface back, where it was not paused; where it was paused it gives
// undefined and does no work, as node's pause does. A closed interface
// throws ERR_USE_AFTER_CLOSE.
//
pub fn pause_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    if (node_tty.field_bool(rt, holder, "closed")) {
        return throw_use_after_close(rt);
    }
    if (node_tty.field_bool(rt, holder, "paused")) {
        return undefined_value;
    }
    node_tty.set_field_bool(rt, holder, "paused", true);
    try node_shared.set_property(rt, call.this, "paused", true_value);
    const input = node_tty.field(rt, holder, "input");
    _ = try call_optional_method(rt, input, "pause", &.{});
    _ = try node_tty.call_method(rt, call.this, "emit", &.{
        define.key_of(rt, "pause"),
    });
    assert(node_tty.field_bool(rt, holder, "paused"));
    return call.this;
}

//
// resume(): resumes the input stream and emits resume synchronously, giving
// the interface back, where it was paused; where it was not paused it gives
// undefined and does no work, as node's resume does. A closed interface
// throws ERR_USE_AFTER_CLOSE.
//
pub fn resume_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    if (node_tty.field_bool(rt, holder, "closed")) {
        return throw_use_after_close(rt);
    }
    if (!node_tty.field_bool(rt, holder, "paused")) {
        return undefined_value;
    }
    node_tty.set_field_bool(rt, holder, "paused", false);
    try node_shared.set_property(rt, call.this, "paused", false_value);
    const input = node_tty.field(rt, holder, "input");
    const resume_method = try property_required(rt, input, "resume");
    if (!node_tty.is_function(resume_method)) {
        return errors.throw_type_error(rt, "input.resume is not a function");
    }
    _ = try node_tty.call_value(rt, resume_method, input, &.{});
    _ = try node_tty.call_method(rt, call.this, "emit", &.{
        define.key_of(rt, "resume"),
    });
    assert(!node_tty.field_bool(rt, holder, "paused"));
    return call.this;
}

//
// The callback wrapper a question with an abort signal calls on its answer:
// takes the abort listener off and calls the callback it holds with the
// answer, as node's wrapper does. Where the question had no callback the
// disposable itself is the callback, which this wrapper also stands for by
// only taking the listener off.
//
pub fn question_answer_wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const holder = node_tty.field(rt, record, "holder");
    try remove_question_listener(rt, holder);
    const callback = node_tty.field(rt, record, "callback");
    if (node_tty.is_function(callback)) {
        const interface = node_tty.field(rt, holder, "interface");
        return node_tty.call_value(rt, callback, interface, &.{argument(call, 0)});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Starts a question as node's internal question does: where a question
// callback already waits, the prompt is written again and the waiting
// question stands; otherwise the prompt is saved, the query becomes the
// prompt, the callback is recorded and the prompt is written. A query that
// is no string throws where it is written, with the callback already
// recorded and the prompt already set, as node's does.
//
pub fn start_question(rt: *Runtime, holder: Value, query: Value, callback: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try sync_from_interface(rt, holder);
    const waiting = node_tty.field(rt, holder, "questionCallback");
    if (node_tty.is_function(waiting)) {
        try write_prompt(rt, holder, true);
        return;
    }
    const prompt = node_tty.field(rt, holder, "prompt");
    node_tty.set_field(rt, holder, "oldPrompt", prompt);
    node_tty.set_field(rt, holder, "prompt", query);
    node_tty.set_field(rt, holder, "questionCallback", callback);
    try write_prompt(rt, holder, false);
    assert(node_tty.field(rt, holder, "questionCallback") == callback);
}

//
// Takes a waiting question back as node's question cancel does: the callback
// is dropped, the saved prompt is restored and a carriage return and line
// feed are written, so the next line is a line event again.
//
pub fn cancel_question(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    node_tty.set_field(rt, holder, "questionCallback", null_value);
    node_tty.set_field(rt, holder, "questionResolve", undefined_value);
    node_tty.set_field(rt, holder, "questionReject", undefined_value);
    const old_prompt = node_tty.field(rt, holder, "oldPrompt");
    node_tty.set_field(rt, holder, "prompt", old_prompt);
    try write_to_output(rt, holder, node_shared.text_value(rt, "\r\n"));
    assert(node_tty.field(rt, holder, "questionCallback") == null_value);
}

//
// An abort signal's abort event for a waiting question: takes the question
// back and, for a promises question, rejects it with an AbortError whose
// cause is the signal's reason, as node's does.
//
pub fn question_abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const holder = node_tty.field(rt, record, "holder");
    try cancel_question(rt, holder);
    const reject = node_tty.field(rt, record, "reject");
    if (node_tty.is_function(reject)) {
        const signal = node_tty.field(rt, record, "signal");
        const made = try make_abort_error(rt, holder, signal, undefined_value);
        _ = try node_tty.call_value(rt, reject, undefined_value, &.{made});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Makes an AbortError as node's promises question rejects with: the message
// given, or node's default where none is, and the signal's reason as cause
// where a signal is given.
//
pub fn make_abort_error(
    rt: *Runtime,
    holder: Value,
    signal: Value,
    message: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    const state = node_tty.field(rt, holder, "state");
    const constructor = try node_shared.state_get(rt, state, "AbortError");
    var options = undefined_value;
    if (value_module.is_object(signal)) {
        const reason = try node_tty.optional_property(rt, signal, "reason");
        options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "cause", reason);
    }
    const made = try function.construct(rt, constructor, &.{ message, options }, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Removes a waiting question's abort listener from its signal where the
// signal allows it, so an abort after the answer does no work, as node's
// disposable does.
//
pub fn remove_question_listener(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const signal = node_tty.field(rt, holder, "questionSignal");
    const listener = node_tty.field(rt, holder, "questionAbortListener");
    node_tty.set_field(rt, holder, "questionAbortListener", undefined_value);
    node_tty.set_field(rt, holder, "questionSignal", undefined_value);
    if (!value_module.is_object(signal) or !node_tty.is_function(listener)) {
        return;
    }
    const remove = try node_tty.optional_property(rt, signal, "removeEventListener");
    if (node_tty.is_function(remove)) {
        _ = try node_tty.call_value(rt, remove, signal, &.{
            define.key_of(rt, "abort"),
            listener,
        });
    }
    assert(value_module.is_object(holder));
}

//
// Hears a question's abort signal: aborting it takes the question back and
// rejects a promises question, as node's addAbortListener arrangement does.
// The record holding the holder, signal and reject function is given back
// for the answer wrapper to take the listener off through.
//
pub fn hear_question_signal(
    rt: *Runtime,
    holder: Value,
    signal: Value,
    reject: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    assert(value_module.is_object(signal));
    const state = node_tty.field(rt, holder, "state");
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "holder", holder);
    node_tty.set_field(rt, record, "signal", signal);
    node_tty.set_field(rt, record, "reject", reject);
    const listener = node_tty.make_closure(
        rt,
        question_abort_body,
        "onabort",
        0,
        state,
        record,
    );
    node_tty.set_field(rt, holder, "questionSignal", signal);
    node_tty.set_field(rt, holder, "questionAbortListener", listener);
    const add = try node_tty.optional_property(rt, signal, "addEventListener");
    if (node_tty.is_function(add)) {
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "once", true_value);
        _ = try node_tty.call_value(rt, add, signal, &.{
            define.key_of(rt, "abort"),
            listener,
            options,
        });
    }
    assert(value_module.is_object(record));
    return record;
}

//
// question(query, options, callback): node's legacy question. The callback
// is the options argument where that is a function, an options value that is
// null or no object is no options, a signal in the options is validated and
// an aborted one returns without writing the query or calling back, and the
// question starts only where a callback function stands, so a question with
// no callback writes nothing and the next line is a line event. A closed
// interface throws ERR_USE_AFTER_CLOSE where the question would start.
//
pub fn question_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (node_tty.is_function(options)) {
        callback = options;
    }
    if (options == null_value or !node_shared.has_object_type(options)) {
        options = undefined_value;
    }
    const signal = try node_tty.optional_property(rt, options, "signal");
    if (conversions.to_boolean(signal)) {
        const validate = try node_shared.state_get(rt, state, "validateAbortSignal");
        const name = node_shared.text_value(rt, "options.signal");
        _ = try node_tty.call_value(rt, validate, undefined_value, &.{ signal, name });
        const aborted = try node_tty.optional_property(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            return undefined_value;
        }
        const record = try hear_question_signal(rt, holder, signal, undefined_value);
        node_tty.set_field(rt, record, "callback", callback);
        callback = node_tty.make_closure(
            rt,
            question_answer_wrapper_body,
            "",
            1,
            state,
            record,
        );
    }
    if (node_tty.is_function(callback)) {
        if (node_tty.field_bool(rt, holder, "closed")) {
            return throw_use_after_close(rt);
        }
        try start_question(rt, holder, argument(call, 0), callback);
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The promisify custom question: a promise for the answer to the query,
// with the options a program gives it, as util.promisify(question) gives by
// calling this function. It follows the promises question path, so a bad
// query or signal rejects rather than throwing.
//
pub fn question_promisify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    const made = try promises_question(rt, state, holder, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(made));
    return made;
}

//
// question(query, options) of the promises interface: a promise for the
// next line, as node's gives. Errors the executor meets, a bad query, a bad
// signal or a closed interface among them, reject the promise rather than
// throwing, as a promise executor's throw does.
//
pub fn promises_question_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    const made = try promises_question(rt, state, holder, argument(call, 0), options);
    assert(value_module.is_object(made));
    return made;
}

//
// The promises question itself: records the reject function where control-C
// and control-D find it, hears the options signal where one stands,
// rejecting at once with an AbortError where it has aborted, and starts the
// question with the resolve function as its callback. A throw anywhere in
// the executor rejects the promise with it.
//
pub fn promises_question(
    rt: *Runtime,
    state: Value,
    holder: Value,
    query: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const capability = try make_promise_capability(rt);
    promises_question_start(rt, state, holder, query, options, capability) catch {
        const thrown = node_tty.take_exception(rt);
        _ = try node_tty.call_value(rt, capability.reject, undefined_value, &.{thrown});
    };
    assert(value_module.is_object(capability.promise));
    return capability.promise;
}

//
// The executor work of a promises question, whose throw the caller turns
// into the promise's rejection.
//
pub fn promises_question_start(
    rt: *Runtime,
    state: Value,
    holder: Value,
    query: Value,
    options: Value,
    capability: promise.Capability,
) Thrown!void {
    assert(value_module.is_object(holder));
    var callback = capability.resolve;
    const signal = try node_tty.optional_property(rt, options, "signal");
    if (conversions.to_boolean(signal)) {
        const validate = try node_shared.state_get(rt, state, "validateAbortSignal");
        const name = node_shared.text_value(rt, "options.signal");
        _ = try node_tty.call_value(rt, validate, undefined_value, &.{ signal, name });
        const aborted = try node_tty.optional_property(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            const made = try make_abort_error(rt, holder, signal, undefined_value);
            _ = try node_tty.call_value(rt, capability.reject, undefined_value, &.{made});
            return;
        }
        const record = try hear_question_signal(rt, holder, signal, capability.reject);
        node_tty.set_field(rt, record, "callback", capability.resolve);
        callback = node_tty.make_closure(
            rt,
            question_answer_wrapper_body,
            "",
            1,
            state,
            record,
        );
    }
    node_tty.set_field(rt, holder, "questionReject", capability.reject);
    if (node_tty.field_bool(rt, holder, "closed")) {
        return throw_use_after_close(rt);
    }
    try start_question(rt, holder, query, callback);
    assert(node_tty.is_function(callback));
}

//
// write(data, key): feeds data to the interface as input, as node's write
// does. A terminal interface gives the data and key to _ttyWrite, or to the
// dumb handler where the terminal is dumb; a line interface gives the data
// to _normalWrite, which decodes it and throws for a chunk the decoder
// refuses, and an undefined data does no work. A closed interface throws
// ERR_USE_AFTER_CLOSE.
//
pub fn write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    if (node_tty.field_bool(rt, holder, "closed")) {
        return throw_use_after_close(rt);
    }
    const data = argument(call, 0);
    const key = argument(call, 1);
    if (node_tty.field_bool(rt, holder, "terminal")) {
        var parsed = try key_from_object(rt, data, key);
        if (!value_module.is_object(key)) {
            parsed.name = undefined_value;
            parsed.sequence = undefined_value;
            parsed.ctrl = false;
            parsed.meta = false;
            parsed.shift = false;
        }
        try handle_key(rt, holder, parsed);
        return undefined_value;
    }
    try normal_write(rt, holder, data);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Builds a Key from a key object a program gave write(), with the data text
// it gave beside it, reading name, sequence and the modifier keys as node's
// _ttyWrite reads them from the key object. A key that is no object gives a
// key with no name or sequence and no modifiers, as node's empty key does.
//
pub fn key_from_object(rt: *Runtime, data: Value, key: Value) Thrown!Key {
    var name = undefined_value;
    var sequence = undefined_value;
    var ctrl = false;
    var meta = false;
    var shift = false;
    var code = undefined_value;
    if (value_module.is_object(key)) {
        name = try node_shared.property(rt, key, "name");
        sequence = try node_shared.property(rt, key, "sequence");
        ctrl = conversions.to_boolean(try node_shared.property(rt, key, "ctrl"));
        meta = conversions.to_boolean(try node_shared.property(rt, key, "meta"));
        shift = conversions.to_boolean(try node_shared.property(rt, key, "shift"));
        code = try node_shared.property(rt, key, "code");
    }
    var text = data;
    if (!value_module.is_string(text)) {
        text = undefined_value;
    }
    return .{
        .sequence = sequence,
        .name = name,
        .ctrl = ctrl,
        .meta = meta,
        .shift = shift,
        .code = code,
        .text = text,
    };
}

//
// clearLine() on an interface: moves the cursor to the end of the line
// where it stands inside it, writes a carriage return and line feed, and
// clears the line and cursor, as node's clearLine does. It works on a
// closed interface too.
//
pub fn interface_clear_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try clear_interface_line(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The clearLine work itself, for the submit path as well: the cursor move
// to the line's end and the carriage return and line feed are separate
// writes, as node's are.
//
pub fn clear_interface_line(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    const cursor = node_tty.field_number(rt, holder, "cursor");
    const length: f64 = @floatFromInt(text_length(line));
    if (cursor < length) {
        const state = node_tty.field(rt, holder, "state");
        const output = node_tty.field(rt, holder, "output");
        _ = try node_tty.move_cursor_stream(
            rt,
            state,
            output,
            value_module.from_number(length - cursor),
            value_module.from_number(0),
            undefined_value,
        );
    }
    try write_to_output(rt, holder, node_shared.text_value(rt, "\r\n"));
    try set_line(rt, holder, node_shared.text_value(rt, ""), 0);
    node_tty.set_field(rt, holder, "lineBuffer", node_shared.text_value(rt, ""));
    assert(node_tty.field_number(rt, holder, "cursor") == 0);
}

//
// getCursorPos(): an object with cols and rows for the cursor's place, from
// the display position of the prompt and line up to the cursor, as node's
// gives.
//
pub fn get_cursor_pos_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const pos = try cursor_pos(rt, holder);
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "cols", value_module.from_number(pos.cols));
    try node_shared.set_property(rt, made, "rows", value_module.from_number(pos.rows));
    assert(value_module.is_object(made));
    return made;
}

//
// emitKeypressEvents(stream, interface): makes `stream` emit a keypress
// event for each key its input holds, as node's does. Calling it again for
// the same stream does no more work, whatever interface the later call
// gives. The interface value, an empty null-prototype object where none is
// given, carries the escapeCodeTimeout and takes the sawKeyPress and
// isCompletionEnabled settings the decoder makes, as node's does.
//
pub fn emit_keypress_events_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var iface = argument(call, 1);
    if (iface == undefined_value) {
        iface = object.create_object(rt, null_value);
    }
    try enable_keypress_events(rt, state, argument(call, 0), iface);
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Makes `stream` emit keypress events where it does not already, in node's
// order: a stream that already holds a keypress decoder is left alone, the
// decoder and its escape state are made, the escapeCodeTimeout is read from
// the interface value with node's default where it gives none, and a data
// listener is heard where a keypress listener already waits or a
// newListener listener where none does, so data is only decoded while a
// keypress listener waits. The decoder state sits in a WeakMap here where
// node puts it on the stream under symbols, which is why a second call is
// the no-op node's symbol check makes it.
//
pub fn enable_keypress_events(
    rt: *Runtime,
    state: Value,
    stream: Value,
    iface: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    if (!value_module.is_object(stream)) {
        if (stream == null_value) {
            const message = "Cannot read properties of null (reading 'Symbol(keypress-decoder)')";
            return errors.throw_type_error(rt, message);
        }
        if (stream == undefined_value) {
            const message =
                "Cannot read properties of undefined (reading 'Symbol(keypress-decoder)')";
            return errors.throw_type_error(rt, message);
        }
        if (value_module.is_string(stream)) {
            const held = try conversions.to_string(rt, stream);
            var text = node_shared.text_value(
                rt,
                "Cannot create property 'Symbol(keypress-decoder)' on string '",
            );
            text = try text_join(rt, text, held);
            text = try text_join(rt, text, node_shared.text_value(rt, "'"));
            const constructor = try node_shared.read_global(rt, "TypeError");
            const made = try function.construct(rt, constructor, &.{text}, constructor);
            return runtime_state.throw_value(rt, made);
        }
        const message = "Cannot create property 'Symbol(keypress-decoder)' on a primitive value";
        return errors.throw_type_error(rt, message);
    }
    const states = try state_weak_map(rt, state, "keypressStates");
    const held = try node_shared.call_weak_map(rt, states, "get", &.{stream});
    if (value_module.is_object(held)) {
        return;
    }
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "state", state);
    node_tty.set_field(rt, record, "stream", stream);
    node_tty.set_field(rt, record, "iface", iface);
    node_tty.set_field(rt, record, "pending", node_shared.text_value(rt, ""));
    node_tty.set_field(rt, record, "timer", undefined_value);
    const decoder_constructor = try node_shared.state_get(rt, state, "StringDecoder");
    const decoder = try function.construct(
        rt,
        decoder_constructor,
        &.{node_shared.text_value(rt, "utf8")},
        decoder_constructor,
    );
    node_tty.set_field(rt, record, "decoder", decoder);
    var timeout: f64 = 500;
    const given_timeout = try node_tty.optional_property(rt, iface, "escapeCodeTimeout");
    if (given_timeout != undefined_value) {
        timeout = try conversions.to_number(rt, given_timeout);
    }
    node_tty.set_field_number(rt, record, "escapeCodeTimeout", timeout);
    _ = try node_shared.call_weak_map(rt, states, "set", &.{ stream, record });
    const data_listener = node_tty.make_closure(rt, keypress_data_body, "onData", 1, state, record);
    node_tty.set_field(rt, record, "dataListener", data_listener);
    const new_listener = node_tty.make_closure(
        rt,
        keypress_new_listener_body,
        "onNewListener",
        1,
        state,
        record,
    );
    node_tty.set_field(rt, record, "newListener", new_listener);
    const count = try keypress_listener_count(rt, stream);
    if (count > 0) {
        _ = try node_tty.call_method(rt, stream, "on", &.{
            define.key_of(rt, "data"),
            data_listener,
        });
    } else {
        _ = try node_tty.call_method(rt, stream, "on", &.{
            define.key_of(rt, "newListener"),
            new_listener,
        });
    }
    assert(value_module.is_object(record));
}

//
// Returns how many keypress listeners a stream holds, through its
// listenerCount method as node's emitKeypressEvents reads it, throwing
// where the stream gives no such method as node's does.
//
pub fn keypress_listener_count(rt: *Runtime, stream: Value) Thrown!f64 {
    assert(value_module.is_object(stream));
    const listener_count = try node_tty.optional_property(rt, stream, "listenerCount");
    if (!node_tty.is_function(listener_count)) {
        return errors.throw_type_error(rt, "stream.listenerCount is not a function");
    }
    const count = try node_tty.call_value(rt, listener_count, stream, &.{
        define.key_of(rt, "keypress"),
    });
    if (!value_module.is_number(count)) {
        return 0;
    }
    const held = value_module.to_number_unchecked(count);
    assert(held >= 0 or held != held);
    return held;
}

//
// A keypress stream's newListener event: where a keypress listener is being
// added, the data listener is heard and this listener comes off, as node's
// does.
//
pub fn keypress_new_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const event = argument(call, 0);
    if (value_module.is_string(event) and string.equals_latin1(rt, event, "keypress")) {
        const stream = node_tty.field(rt, record, "stream");
        const data_listener = node_tty.field(rt, record, "dataListener");
        _ = try node_tty.call_method(rt, stream, "on", &.{
            define.key_of(rt, "data"),
            data_listener,
        });
        const new_listener = node_tty.field(rt, record, "newListener");
        _ = try call_optional_method(rt, stream, "removeListener", &.{
            define.key_of(rt, "newListener"),
            new_listener,
        });
    }
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// Sets the sawKeyPress and isCompletionEnabled settings on a keypress
// record's interface value, as node's decoder does while it works through a
// chunk: sawKeyPress where the whole chunk is one character, and
// isCompletionEnabled only at the last character of the chunk. Where the
// interface is one of this module's interfaces, its holder takes the same
// settings, so tab completion sees them.
//
pub fn set_keypress_iface_state(
    rt: *Runtime,
    record: Value,
    saw_key_press: bool,
    completion_enabled: bool,
) Thrown!void {
    assert(value_module.is_object(record));
    const iface = node_tty.field(rt, record, "iface");
    if (value_module.is_object(iface)) {
        try node_shared.set_property(
            rt,
            iface,
            "isCompletionEnabled",
            value_module.from_boolean(completion_enabled),
        );
        const state = node_tty.field(rt, record, "state");
        const holders = try state_weak_map(rt, state, "holders");
        const holder = try node_shared.call_weak_map(rt, holders, "get", &.{iface});
        if (value_module.is_object(holder)) {
            node_tty.set_field_bool(rt, holder, "sawKeyPress", saw_key_press);
            node_tty.set_field_bool(rt, holder, "isCompletionEnabled", completion_enabled);
        }
    }
    assert(value_module.is_object(record));
}

//
// A keypress stream's data event, as node's onData does: where no keypress
// listener waits, the data listener comes off and the newListener listener
// goes back on; otherwise the chunk is decoded, the interface settings are
// made, and each character goes through the escape decoder, with an escape
// at the tail waiting escapeCodeTimeout for its rest. A keypress listener
// that throws leaves the decoder restarted, with no partial sequence held,
// and the throw goes on.
//
pub fn keypress_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const stream = node_tty.field(rt, record, "stream");
    const count = try keypress_listener_count(rt, stream);
    if (count <= 0) {
        const data_listener = node_tty.field(rt, record, "dataListener");
        _ = try call_optional_method(rt, stream, "removeListener", &.{
            define.key_of(rt, "data"),
            data_listener,
        });
        const new_listener = node_tty.field(rt, record, "newListener");
        _ = try node_tty.call_method(rt, stream, "on", &.{
            define.key_of(rt, "newListener"),
            new_listener,
        });
        return undefined_value;
    }
    const decoder = node_tty.field(rt, record, "decoder");
    const text = try node_tty.call_method(rt, decoder, "write", &.{argument(call, 0)});
    assert(value_module.is_string(text));
    if (text_length(text) == 0) {
        return undefined_value;
    }
    try clear_keypress_timer(rt, record);
    const saw = char_length_at(rt, text, 0) == text_length(text);
    try set_keypress_iface_state(rt, record, saw, false);
    const pending = node_tty.field(rt, record, "pending");
    const whole = try text_join(rt, pending, text);
    node_tty.set_field(rt, record, "pending", node_shared.text_value(rt, ""));
    parse_keys(rt, record, whole, false) catch {
        const thrown = node_tty.take_exception(rt);
        node_tty.set_field(rt, record, "pending", node_shared.text_value(rt, ""));
        return runtime_state.throw_value(rt, thrown);
    };
    const held = node_tty.field(rt, record, "pending");
    if (text_length(held) > 0) {
        try schedule_keypress_flush(rt, record);
    }
    assert(value_module.is_string(text));
    return undefined_value;
}

//
// Schedules the flush of an incomplete escape sequence after the record's
// escapeCodeTimeout, as node's setTimeout for an escape at the tail does.
// The wait is the timer's own, so a wait of zero still flushes on the timer
// rather than at once.
//
pub fn schedule_keypress_flush(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const timeout = node_tty.field_number(rt, record, "escapeCodeTimeout");
    const state = node_tty.field(rt, record, "state");
    const flush = node_tty.make_closure(rt, keypress_flush_body, "triggerEscape", 0, state, record);
    const set_timeout = try node_shared.read_global(rt, "setTimeout");
    const timer = try node_tty.call_value(rt, set_timeout, undefined_value, &.{
        flush,
        value_module.from_number(timeout),
    });
    node_tty.set_field(rt, record, "timer", timer);
    assert(object.is_callable(flush));
}

//
// Clears a keypress record's flush timer where one is set.
//
pub fn clear_keypress_timer(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const timer = node_tty.field(rt, record, "timer");
    if (timer == undefined_value) {
        return;
    }
    node_tty.set_field(rt, record, "timer", undefined_value);
    const clear_timeout = node_shared.read_global(rt, "clearTimeout") catch {
        _ = node_tty.take_exception(rt);
        return;
    };
    if (node_tty.is_function(clear_timeout)) {
        _ = try node_tty.call_value(rt, clear_timeout, undefined_value, &.{timer});
    }
    assert(value_module.is_object(record));
}

//
// The flush timer of an incomplete escape sequence: emits it as it stands,
// as node's triggerEscape gives the decoder an empty character.
//
pub fn keypress_flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    node_tty.set_field(rt, record, "timer", undefined_value);
    try flush_keypress_pending(rt, record);
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// Emits a keypress record's incomplete escape sequence as the keys it holds.
//
pub fn flush_keypress_pending(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const pending = node_tty.field(rt, record, "pending");
    node_tty.set_field(rt, record, "pending", node_shared.text_value(rt, ""));
    if (text_length(pending) > 0) {
        try parse_keys(rt, record, pending, true);
    }
    assert(value_module.is_string(pending));
}

//
// Parses input text into keys and emits a keypress event on the record's
// stream for each, setting isCompletionEnabled as the last character of the
// text is reached, as node's decoder does character by character. An
// incomplete escape sequence at the end goes back to the record's pending
// text where `flush` is not set, and goes out as it stands where it is.
//
pub fn parse_keys(rt: *Runtime, record: Value, text: Value, flush: bool) Thrown!void {
    assert(value_module.is_object(record));
    assert(value_module.is_string(text));
    const stream = node_tty.field(rt, record, "stream");
    var index: u32 = 0;
    const length = text_length(text);
    var keys: u32 = 0;
    while (index < length) {
        const parsed = try parse_one_key(rt, text, index, flush);
        if (parsed.consumed == 0) {
            const rest = text_slice(rt, text, index, length);
            node_tty.set_field(rt, record, "pending", rest);
            return;
        }
        index += parsed.consumed;
        keys += 1;
        assert(keys <= length);
        if (index == length) {
            const iface = node_tty.field(rt, record, "iface");
            if (value_module.is_object(iface)) {
                try node_shared.set_property(rt, iface, "isCompletionEnabled", true_value);
                const state = node_tty.field(rt, record, "state");
                const holders = try state_weak_map(rt, state, "holders");
                const holder = try node_shared.call_weak_map(rt, holders, "get", &.{iface});
                if (value_module.is_object(holder)) {
                    node_tty.set_field_bool(rt, holder, "isCompletionEnabled", true);
                }
            }
        }
        const key_object = try make_key_object(rt, parsed.key);
        _ = try node_tty.call_method(rt, stream, "emit", &.{
            define.key_of(rt, "keypress"),
            parsed.key.text,
            key_object,
        });
    }
    assert(index == length);
}

//
// One parsed key and how many units of input text it took. A consumed count
// of zero is an incomplete escape sequence the caller holds for more input.
//
pub const ParsedKey = struct {
    //
    // The key parsed.
    //
    key: Key,

    //
    // How many units of the input text the key took.
    //
    consumed: u32,
};

//
// Parses one key from input text at `index`, as node's keypress decoder
// reads it: an escape sequence, a meta key, a control key or a character.
//
pub fn parse_one_key(rt: *Runtime, text: Value, index: u32, flush: bool) Thrown!ParsedKey {
    assert(value_module.is_string(text));
    assert(index < text_length(text));
    const unit = text_unit(rt, text, index);
    if (unit == 0x1b) {
        return parse_escape_key(rt, text, index, flush);
    }
    const consumed = char_length_at(rt, text, index);
    const sequence = text_slice(rt, text, index, index + consumed);
    return .{
        .key = character_key(rt, sequence, unit),
        .consumed = consumed,
    };
}

//
// Builds the key for one character or control unit of input text, with the
// name and modifiers node gives it: return, enter, tab and backspace by
// name, control letters with ctrl set, letters by their lower-case name
// with shift for upper case, digits and space by name, and no name for
// punctuation or any other character.
//
pub fn character_key(rt: *Runtime, sequence: Value, unit: u16) Key {
    assert(value_module.is_string(sequence));
    var name: Value = undefined_value;
    var ctrl = false;
    var shift = false;
    if (unit == '\r') {
        name = node_shared.text_value(rt, "return");
    } else if (unit == '\n') {
        name = node_shared.text_value(rt, "enter");
    } else if (unit == '\t') {
        name = node_shared.text_value(rt, "tab");
    } else if (unit == 0x08 or unit == 0x7f) {
        name = node_shared.text_value(rt, "backspace");
    } else if (unit == 0x00) {
        name = node_shared.text_value(rt, "`");
        ctrl = true;
    } else if (unit >= 0x01 and unit <= 0x1a) {
        var buffer: [1]u8 = .{@intCast(unit + 'a' - 1)};
        name = node_shared.text_value(rt, &buffer);
        ctrl = true;
    } else if (unit >= 'A' and unit <= 'Z') {
        var buffer: [1]u8 = .{@intCast(unit - 'A' + 'a')};
        name = node_shared.text_value(rt, &buffer);
        shift = true;
    } else if (unit >= 'a' and unit <= 'z') {
        var buffer: [1]u8 = .{@intCast(unit)};
        name = node_shared.text_value(rt, &buffer);
    } else if (unit >= '0' and unit <= '9') {
        var buffer: [1]u8 = .{@intCast(unit)};
        name = node_shared.text_value(rt, &buffer);
    } else if (unit == ' ') {
        name = node_shared.text_value(rt, "space");
    }
    return .{
        .sequence = sequence,
        .name = name,
        .ctrl = ctrl,
        .meta = false,
        .shift = shift,
        .code = undefined_value,
        .text = sequence,
    };
}

//
// Parses one escape key from input text at `index`, where the unit is ESC: a
// CSI or SS3 sequence with its code, or a meta key with the character after
// ESC. An incomplete sequence consumes no units where `flush` is not set,
// and an escape alone at the flush is the escape key, as node's decoder
// gives it when its wait runs out.
//
pub fn parse_escape_key(rt: *Runtime, text: Value, index: u32, flush: bool) Thrown!ParsedKey {
    assert(text_unit(rt, text, index) == 0x1b);
    const length = text_length(text);
    if (index + 1 >= length) {
        if (!flush) {
            return incomplete_key(rt, text, index);
        }
        const sequence = text_slice(rt, text, index, length);
        return .{
            .key = .{
                .sequence = sequence,
                .name = node_shared.text_value(rt, "escape"),
                .ctrl = false,
                .meta = true,
                .shift = false,
                .code = undefined_value,
                .text = undefined_value,
            },
            .consumed = 1,
        };
    }
    const second = text_unit(rt, text, index + 1);
    if (second == '[') {
        return parse_csi_key(rt, text, index, flush);
    }
    if (second == 'O') {
        return parse_ss3_key(rt, text, index, flush);
    }
    const consumed = char_length_at(rt, text, index + 1);
    const sequence = text_slice(rt, text, index, index + 1 + consumed);
    var key = character_key(rt, text_slice(rt, text, index + 1, index + 1 + consumed), second);
    key.sequence = sequence;
    key.meta = true;
    key.text = undefined_value;
    if (second == 0x1b) {
        key.name = node_shared.text_value(rt, "escape");
        key.ctrl = false;
    }
    return .{
        .key = key,
        .consumed = 1 + consumed,
    };
}

//
// Gives an incomplete escape sequence result, consuming no units, for the
// caller to hold until more input arrives.
//
pub fn incomplete_key(rt: *Runtime, text: Value, index: u32) ParsedKey {
    assert(value_module.is_string(text));
    assert(index < text_length(text));
    const sequence = text_slice(rt, text, index, text_length(text));
    return .{
        .key = .{
            .sequence = sequence,
            .name = undefined_value,
            .ctrl = false,
            .meta = true,
            .shift = false,
            .code = undefined_value,
            .text = undefined_value,
        },
        .consumed = 0,
    };
}

//
// Parses a CSI escape sequence, ESC [ parameters final, from input text at
// `index`, with the key name, modifiers and code node gives it. The
// parameter text node recognises is digits and semicolons in the forms its
// decoder matches: a final byte after no parameters, after one number, or
// after a number, a semicolon and one modifier digit. Anything else ends
// the sequence where node's match ends, with the name "undefined" and the
// rest of the text parsed as keys of its own, as node's decoder gives for
// mouse and private sequences and for parameters it does not know.
//
pub fn parse_csi_key(rt: *Runtime, text: Value, index: u32, flush: bool) Thrown!ParsedKey {
    assert(text_unit(rt, text, index + 1) == '[');
    const length = text_length(text);
    var at = index + 2;
    if (at < length and text_unit(rt, text, at) == '[') {
        if (at + 1 >= length) {
            if (!flush) {
                return incomplete_key(rt, text, index);
            }
            return unknown_csi_key(rt, text, index, length);
        }
        const final = text_unit(rt, text, at + 1);
        var name: ?[]const u8 = null;
        switch (final) {
            'A' => name = "f1",
            'B' => name = "f2",
            'C' => name = "f3",
            'D' => name = "f4",
            'E' => name = "f5",
            else => name = null,
        }
        if (name) |held| {
            return .{
                .key = .{
                    .sequence = text_slice(rt, text, index, at + 2),
                    .name = node_shared.text_value(rt, held),
                    .ctrl = false,
                    .meta = false,
                    .shift = false,
                    .code = text_slice(rt, text, index + 1, at + 2),
                    .text = undefined_value,
                },
                .consumed = at + 2 - index,
            };
        }
        return unknown_csi_key(rt, text, index, at + 1);
    }
    var first_digits: u32 = 0;
    while (at < length) {
        const unit = text_unit(rt, text, at);
        if (unit < '0' or unit > '9') {
            break;
        }
        at += 1;
        first_digits += 1;
    }
    var modifier_digit: ?u16 = null;
    var has_semicolon = false;
    if (at < length and text_unit(rt, text, at) == ';') {
        has_semicolon = true;
        if (at + 1 < length) {
            const unit = text_unit(rt, text, at + 1);
            if (unit >= '0' and unit <= '9') {
                modifier_digit = unit;
            }
        }
    }
    var end = at;
    if (has_semicolon) {
        if (modifier_digit != null) {
            end = at + 2;
        } else {
            end = at + 1;
        }
    }
    if (end >= length) {
        if (!flush) {
            return incomplete_key(rt, text, index);
        }
        return unknown_csi_key(rt, text, index, length);
    }
    const final = text_unit(rt, text, end);
    if (final < 0x40 or final > 0x7e) {
        return unknown_csi_key(rt, text, index, end + 1);
    }
    if (has_semicolon and modifier_digit == null) {
        return unknown_csi_key(rt, text, index, end + 1);
    }
    const parameters = text_slice(rt, text, index + 2, at);
    const sequence = text_slice(rt, text, index, end + 1);
    var modifiers = csi_modifiers(modifier_digit);
    if (!has_semicolon and first_digits == 1 and final != '~') {
        modifiers = csi_modifiers(text_unit(rt, parameters, 0));
        if (text_unit(rt, parameters, 0) == '0') {
            modifiers.ctrl = true;
            modifiers.meta = true;
            modifiers.shift = true;
        }
    }
    if (final == 'Z') {
        modifiers.shift = true;
    }
    const name = csi_key_name(rt, parameters, final, has_semicolon);
    if (name == null) {
        return unknown_csi_key(rt, text, index, end + 1);
    }
    var code = text_slice(rt, text, index + 1, end + 1);
    if (true) {
        if (final == '~') {
            const first = csi_first_parameter(rt, parameters);
            var buffer: [24]u8 = undefined;
            var code_length = node_tty.append_text(&buffer, 0, "[");
            code_length = node_tty.append_number_text(
                &buffer,
                code_length,
                @floatFromInt(first),
            );
            code_length = node_tty.append_text(&buffer, code_length, "~");
            code = node_shared.text_value(rt, buffer[0..code_length]);
        } else {
            var buffer: [4]u8 = .{ '[', 0, 0, 0 };
            buffer[1] = @intCast(final);
            code = node_shared.text_value(rt, buffer[0..2]);
        }
    }
    return .{
        .key = .{
            .sequence = sequence,
            .name = node_shared.text_value(rt, name.?),
            .ctrl = modifiers.ctrl,
            .meta = modifiers.meta,
            .shift = modifiers.shift,
            .code = code,
            .text = undefined_value,
        },
        .consumed = end + 1 - index,
    };
}

//
// Gives the key node's decoder gives for a CSI sequence it does not know:
// the sequence up to `end`, the name "undefined" as a string, no modifiers
// and the code from the bracket to `end`.
//
pub fn unknown_csi_key(rt: *Runtime, text: Value, index: u32, end: u32) ParsedKey {
    assert(end > index + 1);
    assert(end <= text_length(text));
    return .{
        .key = .{
            .sequence = text_slice(rt, text, index, end),
            .name = node_shared.text_value(rt, "undefined"),
            .ctrl = false,
            .meta = false,
            .shift = false,
            .code = text_slice(rt, text, index + 1, end),
            .text = undefined_value,
        },
        .consumed = end - index,
    };
}

//
// The modifiers a CSI sequence's modifier digit names, and whether a
// modifier parameter was present at all.
//
pub const Modifiers = struct {
    //
    // Whether the control key was held.
    //
    ctrl: bool,

    //
    // Whether the meta key was held.
    //
    meta: bool,

    //
    // Whether the shift key was held.
    //
    shift: bool,

    //
    // Whether the sequence held a modifier parameter.
    //
    present: bool,
};

//
// Returns the modifiers a CSI modifier digit names: two is shift, three
// meta, four both, five control, six control and shift, seven control and
// meta, eight all three and nine meta, as node's decoder reads the digit
// past the semicolon. No digit is no modifiers.
//
pub fn csi_modifiers(digit: ?u16) Modifiers {
    var result: Modifiers = .{
        .ctrl = false,
        .meta = false,
        .shift = false,
        .present = false,
    };
    const held = digit orelse return result;
    result.present = true;
    const value = held - '0';
    if (value == 2 or value == 4 or value == 6 or value == 8) {
        result.shift = true;
    }
    if (value == 3 or value == 4 or value == 7 or value == 8 or value == 9) {
        result.meta = true;
    }
    if (value >= 5 and value <= 8) {
        result.ctrl = true;
    }
    assert(result.present);
    return result;
}

//
// Returns the first numeric parameter of CSI parameters, or zero where there
// is none.
//
pub fn csi_first_parameter(rt: *Runtime, parameters: Value) u32 {
    assert(value_module.is_string(parameters));
    var value: u32 = 0;
    var index: u32 = 0;
    const length = text_length(parameters);
    while (index < length) : (index += 1) {
        const unit = text_unit(rt, parameters, index);
        if (unit < '0' or unit > '9') {
            break;
        }
        value = value * 10 + (unit - '0');
        assert(value < 1000000);
    }
    return value;
}

//
// Returns the key name a CSI sequence gives, by its final unit and first
// parameter, or null where node gives the name "undefined". A sequence with
// a modifier parameter and a first parameter node does not know for that
// final byte is one of those, as is a two-digit first parameter before a
// letter final byte other than the function keys.
//
pub fn csi_key_name(
    rt: *Runtime,
    parameters: Value,
    final: u16,
    has_semicolon: bool,
) ?[]const u8 {
    assert(value_module.is_string(parameters));
    const first = csi_first_parameter(rt, parameters);
    const digits = text_length(parameters);
    if (has_semicolon and digits == 0) {
        return null;
    }
    switch (final) {
        'A' => {
            if (digits <= 1) {
                return "up";
            }
            return null;
        },
        'B' => {
            if (digits <= 1) {
                return "down";
            }
            return null;
        },
        'C' => {
            if (digits <= 1) {
                return "right";
            }
            return null;
        },
        'D' => {
            if (digits <= 1) {
                return "left";
            }
            return null;
        },
        'E' => {
            if (digits <= 1) {
                return "clear";
            }
            return null;
        },
        'F' => {
            if (digits <= 1) {
                return "end";
            }
            return null;
        },
        'H' => {
            if (digits <= 1) {
                return "home";
            }
            return null;
        },
        'P', 'Q', 'R', 'S' => {
            if (digits <= 1) {
                return function_key_name(final - 'P' + 1);
            }
            return null;
        },
        'Z' => {
            if (digits <= 1) {
                return "tab";
            }
            return null;
        },
        '~' => {
            return tilde_key_name(first);
        },
        else => return null,
    }
}

//
// Returns the key name a CSI sequence ending in ~ gives, by its first
// parameter, or null where node gives the name "undefined". The function
// key parameters node knows are the ones terminals send, with the gaps at
// 12, 14, 16, 18 and 22 left unknown.
//
pub fn tilde_key_name(first: u32) ?[]const u8 {
    switch (first) {
        1, 7 => return "home",
        2 => return "insert",
        3 => return "delete",
        4, 8 => return "end",
        5 => return "pageup",
        6 => return "pagedown",
        11 => return "f1",
        13 => return "f3",
        15 => return "f5",
        17 => return "f6",
        19 => return "f8",
        20 => return "f9",
        21 => return "f10",
        23 => return "f11",
        24 => return "f12",
        200 => return "paste-start",
        201 => return "paste-end",
        else => return null,
    }
}

//
// Returns the name of function key `number`, f1 to f12, or null past those.
//
pub fn function_key_name(number: u32) ?[]const u8 {
    switch (number) {
        1 => return "f1",
        2 => return "f2",
        3 => return "f3",
        4 => return "f4",
        5 => return "f5",
        6 => return "f6",
        7 => return "f7",
        8 => return "f8",
        9 => return "f9",
        10 => return "f10",
        11 => return "f11",
        12 => return "f12",
        else => return null,
    }
}

//
// Parses an SS3 escape sequence, ESC O final, from input text at `index`,
// with the key name and code node gives it. A final byte node does not know
// gives the name "undefined" as a string, as node's decoder does.
//
pub fn parse_ss3_key(rt: *Runtime, text: Value, index: u32, flush: bool) Thrown!ParsedKey {
    assert(text_unit(rt, text, index + 1) == 'O');
    const length = text_length(text);
    if (index + 2 >= length) {
        if (!flush) {
            return incomplete_key(rt, text, index);
        }
        return .{
            .key = .{
                .sequence = text_slice(rt, text, index, length),
                .name = node_shared.text_value(rt, "undefined"),
                .ctrl = false,
                .meta = false,
                .shift = false,
                .code = text_slice(rt, text, index + 1, length),
                .text = undefined_value,
            },
            .consumed = length - index,
        };
    }
    const final = text_unit(rt, text, index + 2);
    var name: ?[]const u8 = null;
    switch (final) {
        'P' => name = "f1",
        'Q' => name = "f2",
        'R' => name = "f3",
        'S' => name = "f4",
        'A' => name = "up",
        'B' => name = "down",
        'C' => name = "right",
        'D' => name = "left",
        'H' => name = "home",
        'F' => name = "end",
        else => name = null,
    }
    var name_value = node_shared.text_value(rt, "undefined");
    if (name) |held| {
        name_value = node_shared.text_value(rt, held);
    }
    const sequence = text_slice(rt, text, index, index + 3);
    const code = text_slice(rt, text, index + 1, index + 3);
    return .{
        .key = .{
            .sequence = sequence,
            .name = name_value,
            .ctrl = false,
            .meta = false,
            .shift = false,
            .code = code,
            .text = undefined_value,
        },
        .consumed = 3,
    };
}

//
// Makes the key object a keypress listener receives: sequence, name, ctrl,
// meta and shift in node's order, and code where the key has one. A key a
// program gave write() may hold no sequence, as node's key object then
// holds undefined there.
//
pub fn make_key_object(rt: *Runtime, key: Key) Thrown!Value {
    assert(key.sequence != value_module.empty_value);
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "sequence", key.sequence);
    try node_shared.set_property(rt, made, "name", key.name);
    try node_shared.set_property(rt, made, "ctrl", value_module.from_boolean(key.ctrl));
    try node_shared.set_property(rt, made, "meta", value_module.from_boolean(key.meta));
    try node_shared.set_property(rt, made, "shift", value_module.from_boolean(key.shift));
    if (key.code != undefined_value) {
        try node_shared.set_property(rt, made, "code", key.code);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// A terminal interface's keypress listener: edits the line being edited by
// the key, as node's terminal interface does. A keypress with no key object
// is handled as an empty key, as node's _ttyWrite takes it.
//
pub fn interface_keypress_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const key = try key_from_object(rt, argument(call, 0), argument(call, 1));
    try handle_key(rt, holder, key);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Returns a key's name as text, or null where the key has no name. The text
// borrows the name string and is read before the next allocation.
//
pub fn key_name_text(rt: *Runtime, key: Key) ?[]const u8 {
    if (!value_module.is_string(key.name)) {
        return null;
    }
    const units = string.units_of(rt, key.name);
    if (units.latin1) |held| {
        return held;
    }
    return null;
}

//
// Returns whether a key's name is `name`.
//
pub fn key_name_is(rt: *Runtime, key: Key, name: []const u8) bool {
    assert(name.len > 0);
    const held = key_name_text(rt, key) orelse return false;
    return std.mem.eql(u8, held, name);
}

//
// Records the line and cursor before an edit on the undo stack, as node's
// _beforeEdit does, so undo gives the state back. The redo stack stands
// until an undo or redo moves states between the stacks, as node's does.
//
pub fn before_edit(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const stack = node_tty.field(rt, holder, "undoStack");
    const entry = node_tty.make_record(rt);
    node_tty.set_field(rt, entry, "line", node_tty.field(rt, holder, "line"));
    node_tty.set_field(rt, entry, "cursor", node_tty.field(rt, holder, "cursor"));
    _ = try node_shared.array_push(rt, stack, entry);
    assert(value_module.is_object(entry));
}

//
// Undo: gives the line and cursor the last edit replaced, recording the
// current state on the redo stack, and refreshes, as node's undo does.
// Where no state waits, nothing happens.
//
pub fn undo_edit(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const stack = node_tty.field(rt, holder, "undoStack");
    const count = try node_shared.array_length(rt, stack);
    if (count == 0) {
        return;
    }
    const redo = node_tty.field(rt, holder, "redoStack");
    const current = node_tty.make_record(rt);
    node_tty.set_field(rt, current, "line", node_tty.field(rt, holder, "line"));
    node_tty.set_field(rt, current, "cursor", node_tty.field(rt, holder, "cursor"));
    _ = try node_shared.array_push(rt, redo, current);
    const entry = try node_shared.array_remove_at(rt, stack, count - 1);
    const line = node_tty.field(rt, entry, "line");
    const cursor = node_tty.field_number(rt, entry, "cursor");
    try set_line(rt, holder, line, cursor);
    try refresh_line(rt, holder);
    assert(value_module.is_string(line));
}

//
// Redo: gives the line and cursor the last undo replaced, recording the
// current state on the undo stack, and refreshes, as node's redo does.
// Where no state waits, nothing happens.
//
pub fn redo_edit(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const stack = node_tty.field(rt, holder, "redoStack");
    const count = try node_shared.array_length(rt, stack);
    if (count == 0) {
        return;
    }
    const undo = node_tty.field(rt, holder, "undoStack");
    const current = node_tty.make_record(rt);
    node_tty.set_field(rt, current, "line", node_tty.field(rt, holder, "line"));
    node_tty.set_field(rt, current, "cursor", node_tty.field(rt, holder, "cursor"));
    _ = try node_shared.array_push(rt, undo, current);
    const entry = try node_shared.array_remove_at(rt, stack, count - 1);
    const line = node_tty.field(rt, entry, "line");
    const cursor = node_tty.field_number(rt, entry, "cursor");
    try set_line(rt, holder, line, cursor);
    try refresh_line(rt, holder);
    assert(value_module.is_string(line));
}

//
// Pushes killed text on the kill ring, as node's _pushToKillRing does for
// the line deletions. Empty text is not pushed, so yank after a kill that
// deleted nothing gives the text killed before it, or nothing where the
// ring is empty.
//
pub fn push_to_kill_ring(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    if (text_length(text) == 0) {
        return;
    }
    const ring = node_tty.field(rt, holder, "killRing");
    _ = try node_shared.array_push(rt, ring, text);
    const count = try node_shared.array_length(rt, ring);
    node_tty.set_field_number(rt, holder, "killRingCursor", @floatFromInt(count - 1));
    assert(count > 0);
}

//
// Yank: inserts the most recently killed text at the cursor, as node's
// control-Y does, and records the yanking state a following meta-Y cycles
// from. Where the ring is empty, nothing happens.
//
pub fn yank(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const ring = node_tty.field(rt, holder, "killRing");
    const count = try node_shared.array_length(rt, ring);
    if (count == 0) {
        return;
    }
    node_tty.set_field_number(rt, holder, "killRingCursor", @floatFromInt(count - 1));
    const text = try node_shared.array_at(rt, ring, count - 1);
    if (!value_module.is_string(text)) {
        return;
    }
    node_tty.set_field_bool(rt, holder, "yanking", true);
    try insert_text(rt, holder, text);
    node_tty.set_field_bool(rt, holder, "yanking", true);
    assert(value_module.is_string(text));
}

//
// Yank pop: where the last key yanked, replaces the yanked text before the
// cursor with the next older entry on the kill ring, cycling to the newest
// past the oldest, as node's meta-Y does. Where the last key did not yank,
// nothing happens.
//
pub fn yank_pop(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!node_tty.field_bool(rt, holder, "yanking")) {
        return;
    }
    const ring = node_tty.field(rt, holder, "killRing");
    const count = try node_shared.array_length(rt, ring);
    if (count == 0) {
        return;
    }
    const cursor_index = node_tty.field_number(rt, holder, "killRingCursor");
    var at: u64 = 0;
    if (cursor_index > 0) {
        at = @intFromFloat(cursor_index);
    }
    const yanked = try node_shared.array_at(rt, ring, at);
    if (!value_module.is_string(yanked)) {
        return;
    }
    var next: u64 = count - 1;
    if (at > 0) {
        next = at - 1;
    }
    const replacement = try node_shared.array_at(rt, ring, next);
    if (!value_module.is_string(replacement)) {
        return;
    }
    try before_edit(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    const yanked_length = text_length(yanked);
    var start = cursor;
    if (cursor >= yanked_length) {
        start = cursor - yanked_length;
    }
    const before = text_slice(rt, line, 0, start);
    const after = text_slice(rt, line, cursor, text_length(line));
    var made = try text_join(rt, before, replacement);
    made = try text_join(rt, made, after);
    const next_cursor = @as(f64, @floatFromInt(start + text_length(replacement)));
    try set_line(rt, holder, made, next_cursor);
    node_tty.set_field_number(rt, holder, "killRingCursor", @floatFromInt(next));
    node_tty.set_field_bool(rt, holder, "yanking", true);
    try refresh_line(rt, holder);
    assert(value_module.is_string(replacement));
}

//
// _ttyWrite(data, key): handles one key for a terminal interface in node's
// order. The previous key is recorded, the yanking state stands only for a
// meta-Y, the substring search is set by an unmodified up or down key and
// taken back by any other key, undo and redo are read from the sequence,
// the escape key is ignored, and control, meta and plain keys take their
// branches. A dumb terminal takes the dumb handler instead, as node's
// constructor arranges. A closed interface does no work, as node's
// listeners are gone once it closes.
//
pub fn handle_key(rt: *Runtime, holder: Value, key: Key) Thrown!void {
    assert(value_module.is_object(holder));
    try sync_from_interface(rt, holder);
    if (node_tty.field_bool(rt, holder, "closed")) {
        return;
    }
    if (node_tty.field_bool(rt, holder, "dumb")) {
        try handle_dumb_key(rt, holder, key);
        return;
    }
    const previous = node_tty.field(rt, holder, "previousKey");
    const key_object = try make_key_object(rt, key);
    node_tty.set_field(rt, holder, "previousKey", key_object);
    if (!(key.meta and key_name_is(rt, key, "y"))) {
        node_tty.set_field_bool(rt, holder, "yanking", false);
    }
    const up_or_down = key_name_is(rt, key, "up") or key_name_is(rt, key, "down");
    if (up_or_down and !key.ctrl and !key.meta and !key.shift) {
        const search = node_tty.field(rt, holder, "substringSearch");
        if (search == null_value and !node_tty.field_bool(rt, holder, "isMultiline")) {
            const line = node_tty.field(rt, holder, "line");
            const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
            const held = text_slice(rt, line, 0, cursor);
            node_tty.set_field(rt, holder, "substringSearch", held);
        }
    } else {
        const search = node_tty.field(rt, holder, "substringSearch");
        if (search != null_value) {
            node_tty.set_field(rt, holder, "substringSearch", null_value);
            const history = node_tty.field(rt, holder, "history");
            const count = try node_shared.array_length(rt, history);
            const index = node_tty.field_number(rt, holder, "historyIndex");
            if (index == @as(f64, @floatFromInt(count))) {
                node_tty.set_field_number(rt, holder, "historyIndex", -1);
            }
        }
    }
    if (value_module.is_string(key.sequence) and text_length(key.sequence) > 0) {
        const held = code_point_at(rt, key.sequence, 0);
        if (held.point == 0x1f) {
            try undo_edit(rt, holder);
            node_tty.set_field_number(rt, holder, "previousCursorCols", -1);
            return;
        }
        if (held.point == 0x1e) {
            try redo_edit(rt, holder);
            node_tty.set_field_number(rt, holder, "previousCursorCols", -1);
            return;
        }
    }
    if (key_name_is(rt, key, "escape")) {
        node_tty.set_field_number(rt, holder, "previousCursorCols", -1);
        return;
    }
    var reset_previous_cols = true;
    if (key.ctrl and key.shift) {
        if (key_name_is(rt, key, "backspace")) {
            try delete_to_start(rt, holder);
        } else if (key_name_is(rt, key, "delete")) {
            try delete_to_end(rt, holder);
        }
    } else if (key.ctrl) {
        try handle_control_key(rt, holder, key);
    } else if (key.meta) {
        try handle_meta_key(rt, holder, key);
    } else {
        const saw_return_at = node_tty.field_number(rt, holder, "sawReturnAt");
        if (saw_return_at != 0 and !key_name_is(rt, key, "enter")) {
            node_tty.set_field_number(rt, holder, "sawReturnAt", 0);
        }
        if (key_name_is(rt, key, "return")) {
            node_tty.set_field_number(rt, holder, "sawReturnAt", try date_now(rt));
            try submit_line(rt, holder);
        } else if (key_name_is(rt, key, "enter")) {
            const held_at = node_tty.field_number(rt, holder, "sawReturnAt");
            const delay = node_tty.field_number(rt, holder, "crlfDelay");
            if (held_at == 0 or try date_now(rt) - held_at > delay) {
                try submit_line(rt, holder);
            }
            node_tty.set_field_number(rt, holder, "sawReturnAt", 0);
        } else if (key_name_is(rt, key, "backspace")) {
            try delete_left(rt, holder);
        } else if (key_name_is(rt, key, "delete")) {
            try delete_right(rt, holder);
        } else if (key_name_is(rt, key, "left")) {
            const line = node_tty.field(rt, holder, "line");
            const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
            const held = char_length_left(rt, line, cursor);
            try move_cursor_by(rt, holder, -@as(f64, @floatFromInt(held)));
        } else if (key_name_is(rt, key, "right")) {
            const line = node_tty.field(rt, holder, "line");
            const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
            const held = char_length_at(rt, line, cursor);
            try move_cursor_by(rt, holder, @floatFromInt(held));
        } else if (key_name_is(rt, key, "home")) {
            try move_cursor_by(rt, holder, -std.math.inf(f64));
        } else if (key_name_is(rt, key, "end")) {
            try move_cursor_by(rt, holder, std.math.inf(f64));
        } else if (key_name_is(rt, key, "up")) {
            reset_previous_cols = false;
            try history_step(rt, holder, 1);
        } else if (key_name_is(rt, key, "down")) {
            reset_previous_cols = false;
            try history_step(rt, holder, -1);
        } else if (key_name_is(rt, key, "tab") and
            node_tty.is_function(node_tty.field(rt, holder, "completer")) and
            node_tty.field_bool(rt, holder, "isCompletionEnabled"))
        {
            var last_was_tab = false;
            if (value_module.is_object(previous)) {
                const previous_name = try node_tty.optional_property(rt, previous, "name");
                if (value_module.is_string(previous_name)) {
                    last_was_tab = string.equals_latin1(rt, previous_name, "tab");
                }
            }
            try complete_line(rt, holder, last_was_tab);
        } else {
            if (value_module.is_string(key.text) and text_length(key.text) > 0) {
                try insert_key_text(rt, holder, key.text);
            }
        }
    }
    if (reset_previous_cols) {
        node_tty.set_field_number(rt, holder, "previousCursorCols", -1);
    }
    try publish_to_interface(rt, holder);
    assert(value_module.is_object(holder));
}

//
// Inserts the text of a plain key, splitting it on line endings as node's
// default key branch does: each part before an ending is inserted and the
// line submitted, and the part after the last ending is inserted.
//
pub fn insert_key_text(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    var start: u32 = 0;
    var index: u32 = 0;
    const length = text_length(text);
    while (index < length) {
        const unit = text_unit(rt, text, index);
        if (unit == '\r' or unit == '\n' or unit == 0x2028 or unit == 0x2029) {
            const part = text_slice(rt, text, start, index);
            try insert_text(rt, holder, part);
            index += 1;
            if (unit == '\r' and index < length and text_unit(rt, text, index) == '\n') {
                index += 1;
            }
            start = index;
            try submit_line(rt, holder);
            if (node_tty.field_bool(rt, holder, "closed")) {
                return;
            }
        } else {
            index += 1;
        }
    }
    const rest = text_slice(rt, text, start, length);
    try insert_text(rt, holder, rest);
    assert(value_module.is_string(text));
}

//
// The dumb terminal key handler, as node's _ttyWriteDumb does: return and
// enter submit the line, control-C emits SIGINT where a listener waits and
// closes otherwise, control-D closes, a key with no text does nothing, and
// any other text is inserted and echoed as it stands, control characters
// included.
//
pub fn handle_dumb_key(rt: *Runtime, holder: Value, key: Key) Thrown!void {
    assert(value_module.is_object(holder));
    const previous = try make_key_object(rt, key);
    node_tty.set_field(rt, holder, "previousKey", previous);
    if (key_name_is(rt, key, "return") or key_name_is(rt, key, "enter")) {
        try submit_line(rt, holder);
        return;
    }
    if (key.ctrl and key_name_is(rt, key, "c")) {
        try interrupt_line(rt, holder);
        return;
    }
    if (key.ctrl and key_name_is(rt, key, "d")) {
        try close_interface(rt, holder);
        try reject_question(rt, holder, "Aborted with Ctrl+D");
        return;
    }
    if (value_module.is_string(key.text) and text_length(key.text) > 0) {
        try insert_text(rt, holder, key.text);
    }
    try publish_to_interface(rt, holder);
    assert(value_module.is_object(holder));
}

//
// Handles a control key for a terminal interface in node's order: c, h, d,
// u, k, a, e, b, f, l, n, p, y, z, w and backspace, delete, left and
// right, with the word and line deletions node's keys give.
//
pub fn handle_control_key(rt: *Runtime, holder: Value, key: Key) Thrown!void {
    assert(value_module.is_object(holder));
    assert(key.ctrl);
    const name = key_name_text(rt, key) orelse return;
    if (std.mem.eql(u8, name, "c")) {
        try interrupt_line(rt, holder);
    } else if (std.mem.eql(u8, name, "h")) {
        try delete_left(rt, holder);
    } else if (std.mem.eql(u8, name, "d")) {
        try end_of_input_key(rt, holder);
    } else if (std.mem.eql(u8, name, "u")) {
        try delete_to_start(rt, holder);
    } else if (std.mem.eql(u8, name, "k")) {
        try delete_to_end(rt, holder);
    } else if (std.mem.eql(u8, name, "a")) {
        try move_cursor_by(rt, holder, -std.math.inf(f64));
    } else if (std.mem.eql(u8, name, "e")) {
        try move_cursor_by(rt, holder, std.math.inf(f64));
    } else if (std.mem.eql(u8, name, "b")) {
        const line = node_tty.field(rt, holder, "line");
        const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
        const held = char_length_left(rt, line, cursor);
        try move_cursor_by(rt, holder, -@as(f64, @floatFromInt(held)));
    } else if (std.mem.eql(u8, name, "f")) {
        const line = node_tty.field(rt, holder, "line");
        const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
        const held = char_length_at(rt, line, cursor);
        try move_cursor_by(rt, holder, @floatFromInt(held));
    } else if (std.mem.eql(u8, name, "l")) {
        try clear_screen(rt, holder);
    } else if (std.mem.eql(u8, name, "n")) {
        try history_step(rt, holder, -1);
    } else if (std.mem.eql(u8, name, "p")) {
        try history_step(rt, holder, 1);
    } else if (std.mem.eql(u8, name, "y")) {
        try yank(rt, holder);
    } else if (std.mem.eql(u8, name, "z")) {
        try suspend_line(rt, holder);
    } else if (std.mem.eql(u8, name, "w") or std.mem.eql(u8, name, "backspace")) {
        try delete_word_left(rt, holder);
    } else if (std.mem.eql(u8, name, "delete")) {
        try delete_word_right(rt, holder);
    } else if (std.mem.eql(u8, name, "left")) {
        try move_word(rt, holder, -1);
    } else if (std.mem.eql(u8, name, "right")) {
        try move_word(rt, holder, 1);
    }
    assert(value_module.is_object(holder));
}

//
// Handles a meta key for a terminal interface: b and f move by a word, d
// and delete delete a word to the right, backspace deletes a word to the
// left and y cycles the kill ring, as node's meta branch does. A meta
// return does nothing, as node's does outside a multiline line.
//
pub fn handle_meta_key(rt: *Runtime, holder: Value, key: Key) Thrown!void {
    assert(value_module.is_object(holder));
    assert(key.meta);
    const name = key_name_text(rt, key) orelse return;
    if (std.mem.eql(u8, name, "b")) {
        try move_word(rt, holder, -1);
    } else if (std.mem.eql(u8, name, "f")) {
        try move_word(rt, holder, 1);
    } else if (std.mem.eql(u8, name, "d") or std.mem.eql(u8, name, "delete")) {
        try delete_word_right(rt, holder);
    } else if (std.mem.eql(u8, name, "backspace")) {
        try delete_word_left(rt, holder);
    } else if (std.mem.eql(u8, name, "y")) {
        try yank_pop(rt, holder);
    }
    assert(value_module.is_object(holder));
}

//
// _line(): saves the previous state, adds the line to the history, clears
// the undo and redo stacks, clears the line on the output and delivers the
// line, in node's order, so a history event comes before the carriage
// return and line feed and the line event after it.
//
pub fn submit_line(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try sync_from_interface(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    assert(value_module.is_string(line));
    try add_history(rt, holder, line);
    node_tty.set_field(rt, holder, "undoStack", node_shared.make_array(rt));
    node_tty.set_field(rt, holder, "redoStack", node_shared.make_array(rt));
    try clear_interface_line(rt, holder);
    try on_line(rt, holder, line);
    assert(value_module.is_string(line));
}

//
// Rejects a waiting promises question with an AbortError carrying
// `message`, as node's control-C and control-D do after closing.
//
pub fn reject_question(rt: *Runtime, holder: Value, message: []const u8) Thrown!void {
    assert(value_module.is_object(holder));
    assert(message.len > 0);
    const reject = node_tty.field(rt, holder, "questionReject");
    if (!node_tty.is_function(reject)) {
        return;
    }
    node_tty.set_field(rt, holder, "questionReject", undefined_value);
    const made = try make_abort_error(
        rt,
        holder,
        undefined_value,
        node_shared.text_value(rt, message),
    );
    _ = try node_tty.call_value(rt, reject, undefined_value, &.{made});
    assert(value_module.is_object(made));
}

//
// Control-C for a terminal interface: emits SIGINT where a listener waits,
// and closes the interface and rejects a waiting promises question where
// none does, as node's does.
//
pub fn interrupt_line(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const interface = node_tty.field(rt, holder, "interface");
    const listeners = try node_tty.call_method(rt, interface, "listenerCount", &.{
        define.key_of(rt, "SIGINT"),
    });
    if (value_module.is_number(listeners) and value_module.to_number_unchecked(listeners) > 0) {
        _ = try node_tty.call_method(rt, interface, "emit", &.{
            define.key_of(rt, "SIGINT"),
        });
        return;
    }
    try close_interface(rt, holder);
    try reject_question(rt, holder, "Aborted with Ctrl+C");
    assert(node_tty.field_bool(rt, holder, "closed"));
}

//
// Control-D for a terminal interface: closes it and rejects a waiting
// promises question where the line being edited is empty, deletes the
// character at the cursor where the cursor stands inside the line, and does
// nothing at the end of a line that holds text, as node's does.
//
pub fn end_of_input_key(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    const cursor = node_tty.field_number(rt, holder, "cursor");
    if (cursor == 0 and text_length(line) == 0) {
        try close_interface(rt, holder);
        try reject_question(rt, holder, "Aborted with Ctrl+D");
        return;
    }
    if (cursor < @as(f64, @floatFromInt(text_length(line)))) {
        try delete_right(rt, holder);
    }
    assert(value_module.is_string(line));
}

//
// Control-Z for a terminal interface: emits SIGTSTP where a listener
// waits, and otherwise takes the input out of raw mode, hears SIGCONT on
// the process once and sends the process SIGTSTP, as node's does. On
// Windows it does nothing. The platform name is read from the process
// global where it stands.
//
pub fn suspend_line(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const process = node_shared.read_global(rt, "process") catch {
        _ = node_tty.take_exception(rt);
        return;
    };
    const platform = try node_tty.optional_property(rt, process, "platform");
    if (value_module.is_string(platform) and string.equals_latin1(rt, platform, "win32")) {
        return;
    }
    const interface = node_tty.field(rt, holder, "interface");
    const listeners = try node_tty.call_method(rt, interface, "listenerCount", &.{
        define.key_of(rt, "SIGTSTP"),
    });
    if (value_module.is_number(listeners) and value_module.to_number_unchecked(listeners) > 0) {
        _ = try node_tty.call_method(rt, interface, "emit", &.{
            define.key_of(rt, "SIGTSTP"),
        });
        return;
    }
    const state = node_tty.field(rt, holder, "state");
    const listener = node_tty.make_closure(rt, sigcont_body, "onSigcont", 0, state, holder);
    _ = try call_optional_method(rt, process, "once", &.{
        define.key_of(rt, "SIGCONT"),
        listener,
    });
    _ = try set_raw_mode(rt, holder, false_value);
    const pid = try node_tty.optional_property(rt, process, "pid");
    _ = try call_optional_method(rt, process, "kill", &.{
        pid,
        define.key_of(rt, "SIGTSTP"),
    });
    assert(value_module.is_object(interface));
}

//
// The process SIGCONT listener control-Z leaves: where the interface is not
// paused it pauses and emits SIGCONT, and either way raw mode goes back on
// and the line refreshes, as node's listener does.
//
pub fn sigcont_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    if (!node_tty.field_bool(rt, holder, "paused")) {
        const interface = node_tty.field(rt, holder, "interface");
        _ = try node_tty.call_method(rt, interface, "pause", &.{});
        _ = try node_tty.call_method(rt, interface, "emit", &.{
            define.key_of(rt, "SIGCONT"),
        });
    }
    _ = try set_raw_mode(rt, holder, true_value);
    try refresh_line(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Control-L for a terminal interface: cursor to the top left, clear to the
// end of the screen and refresh the line, as node's separate writes do.
//
pub fn clear_screen(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = node_tty.field(rt, holder, "state");
    const output = node_tty.field(rt, holder, "output");
    _ = try node_tty.cursor_to_stream(
        rt,
        state,
        output,
        value_module.from_number(0),
        value_module.from_number(0),
        undefined_value,
    );
    _ = try node_tty.clear_screen_down_stream(rt, state, output, undefined_value);
    try refresh_line(rt, holder);
    assert(value_module.is_object(holder));
}

//
// _insertString(text): records the state before the edit, inserts the text
// at the cursor and echoes it where the cursor stands at the end of the
// line and the insert does not wrap or colourise, refreshing otherwise, as
// node's does. Where completion is not enabled, as before the last
// character of a multi-character chunk, the text echoes as it stands
// wherever the cursor is, with colourise forcing the refresh either way.
// Empty text records the state and writes nothing where it echoes, as
// node's does.
//
pub fn insert_text(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    try before_edit(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    const before = text_slice(rt, line, 0, cursor);
    const after = text_slice(rt, line, cursor, text_length(line));
    var made = try text_join(rt, before, text);
    made = try text_join(rt, made, after);
    const next_cursor = @as(f64, @floatFromInt(cursor + text_length(text)));
    const colorize = node_tty.field(rt, holder, "colorize");
    const has_colorize = colorize != undefined_value and colorize != null_value;
    if (!node_tty.field_bool(rt, holder, "isCompletionEnabled")) {
        try set_line(rt, holder, made, next_cursor);
        if (has_colorize) {
            try refresh_line(rt, holder);
        } else {
            try write_to_output(rt, holder, text);
        }
        return;
    }
    if (cursor < text_length(line)) {
        try set_line(rt, holder, made, next_cursor);
        try refresh_line(rt, holder);
        return;
    }
    const old_pos = try cursor_pos(rt, holder);
    try set_line(rt, holder, made, next_cursor);
    const new_pos = try cursor_pos(rt, holder);
    if (old_pos.rows < new_pos.rows or has_colorize) {
        try refresh_line(rt, holder);
    } else {
        try write_to_output(rt, holder, text);
    }
    assert(text_length(made) == text_length(line) + text_length(text));
}

//
// _deleteLeft(): deletes the character before the cursor, a whole code
// point, and refreshes, recording the state before the edit. At the start
// of the line, or on an empty line, nothing happens.
//
pub fn delete_left(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    if (cursor == 0 or text_length(line) == 0) {
        return;
    }
    try before_edit(rt, holder);
    const held = char_length_left(rt, line, cursor);
    try delete_range(rt, holder, cursor - held, cursor, cursor - held);
    assert(node_tty.field_number(rt, holder, "cursor") == @as(f64, @floatFromInt(cursor - held)));
}

//
// _deleteRight(): deletes the character at the cursor, a whole code point,
// and refreshes, recording the state before the edit. At the end of the
// line nothing happens.
//
pub fn delete_right(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    if (cursor >= text_length(line)) {
        return;
    }
    try before_edit(rt, holder);
    const held = char_length_at(rt, line, cursor);
    try delete_range(rt, holder, cursor, cursor + held, cursor);
    assert(value_module.is_string(line));
}

//
// Deletes the units of the line being edited from `start` up to `end`, puts
// the cursor at `cursor` and refreshes the line. The caller records the
// state before the edit, as node's deletion methods do.
//
pub fn delete_range(
    rt: *Runtime,
    holder: Value,
    start: u32,
    end: u32,
    cursor: u32,
) Thrown!void {
    assert(value_module.is_object(holder));
    assert(start <= end);
    const line = node_tty.field(rt, holder, "line");
    const before = text_slice(rt, line, 0, start);
    const after = text_slice(rt, line, end, text_length(line));
    const made = try text_join(rt, before, after);
    try set_line(rt, holder, made, @floatFromInt(cursor));
    try refresh_line(rt, holder);
    assert(text_length(made) + (end - start) == text_length(line));
}

//
// _deleteLineRight(): deletes from the cursor to the end of the line,
// pushes the deleted text on the kill ring and refreshes, recording the
// state before the edit even where nothing is deleted, as node's does.
//
pub fn delete_to_end(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try before_edit(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    const killed = text_slice(rt, line, cursor, text_length(line));
    const kept = text_slice(rt, line, 0, cursor);
    try set_line(rt, holder, kept, @floatFromInt(cursor));
    try push_to_kill_ring(rt, holder, killed);
    try refresh_line(rt, holder);
    assert(value_module.is_string(killed));
}

//
// _deleteLineLeft(): deletes from the start of the line to the cursor,
// pushes the deleted text on the kill ring and refreshes, recording the
// state before the edit even where nothing is deleted, as node's does.
//
pub fn delete_to_start(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try before_edit(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    const killed = text_slice(rt, line, 0, cursor);
    const kept = text_slice(rt, line, cursor, text_length(line));
    try set_line(rt, holder, kept, 0);
    try push_to_kill_ring(rt, holder, killed);
    try refresh_line(rt, holder);
    assert(value_module.is_string(killed));
}

//
// Returns whether a code point is a word character for node's word
// expressions, which is the ASCII word set.
//
pub fn is_word_point(point: u32) bool {
    if (point >= 'a' and point <= 'z') {
        return true;
    }
    if (point >= 'A' and point <= 'Z') {
        return true;
    }
    if (point >= '0' and point <= '9') {
        return true;
    }
    return point == '_';
}

//
// Returns whether a code point is whitespace for node's word expressions,
// the JavaScript whitespace set.
//
pub fn is_space_point(point: u32) bool {
    switch (point) {
        0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680 => return true,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005 => return true,
        0x2006, 0x2007, 0x2008, 0x2009, 0x200a, 0x2028 => return true,
        0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => return true,
        else => return false,
    }
}

//
// Returns the index a word move to the left from `cursor` in `line` lands
// on, as node's reversed expression gives: whitespace before the cursor is
// crossed, then a run of word characters or a run of other non-whitespace
// characters, whichever stands there.
//
pub fn word_left_index(rt: *Runtime, line: Value, cursor: u32) u32 {
    assert(value_module.is_string(line));
    var index = cursor;
    while (index > 0) {
        const held = char_length_left(rt, line, index);
        const point = code_point_at(rt, line, index - held).point;
        if (!is_space_point(point)) {
            break;
        }
        index -= held;
    }
    if (index == 0) {
        return 0;
    }
    const first_held = char_length_left(rt, line, index);
    const first_point = code_point_at(rt, line, index - first_held).point;
    const word = is_word_point(first_point);
    while (index > 0) {
        const held = char_length_left(rt, line, index);
        const point = code_point_at(rt, line, index - held).point;
        if (is_space_point(point)) {
            break;
        }
        if (is_word_point(point) != word) {
            break;
        }
        index -= held;
    }
    assert(index <= cursor);
    return index;
}

//
// Returns the index a word move to the right from `cursor` in `line` lands
// on, as node's expression gives: a run of whitespace, word characters or
// other non-whitespace characters, whichever stands at the cursor, then
// the whitespace after it. Where `delete` is set the other run is every
// non-word character, whitespace included, as node's delete expression
// gives in place of the move expression's non-whitespace run.
//
pub fn word_right_index(rt: *Runtime, line: Value, cursor: u32, delete: bool) u32 {
    assert(value_module.is_string(line));
    const length = text_length(line);
    var index = cursor;
    if (index >= length) {
        return length;
    }
    const first = code_point_at(rt, line, index);
    if (is_space_point(first.point) and !delete) {
        while (index < length) {
            const held = code_point_at(rt, line, index);
            if (!is_space_point(held.point)) {
                break;
            }
            index += held.units;
        }
    } else if (is_word_point(first.point)) {
        while (index < length) {
            const held = code_point_at(rt, line, index);
            if (!is_word_point(held.point)) {
                break;
            }
            index += held.units;
        }
    } else {
        while (index < length) {
            const held = code_point_at(rt, line, index);
            if (is_word_point(held.point)) {
                break;
            }
            if (!delete and is_space_point(held.point)) {
                break;
            }
            index += held.units;
        }
    }
    while (index < length) {
        const held = code_point_at(rt, line, index);
        if (!is_space_point(held.point)) {
            break;
        }
        index += held.units;
    }
    assert(index >= cursor);
    return index;
}

//
// Returns the index a word move from `cursor` in `line` lands on in the
// direction `step` names.
//
pub fn word_index(rt: *Runtime, line: Value, cursor: u32, step: i32) u32 {
    assert(value_module.is_string(line));
    assert(step == 1 or step == -1);
    if (step < 0) {
        return word_left_index(rt, line, cursor);
    }
    return word_right_index(rt, line, cursor, false);
}

//
// _wordLeft() and _wordRight(): moves the cursor by a word in the direction
// `step` names, where the cursor stands inside the line, as node's do.
//
pub fn move_word(rt: *Runtime, holder: Value, step: i32) Thrown!void {
    assert(value_module.is_object(holder));
    assert(step == 1 or step == -1);
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    if (step < 0 and cursor == 0) {
        return;
    }
    if (step > 0 and cursor >= text_length(line)) {
        return;
    }
    const next = word_index(rt, line, cursor, step);
    const held_next: f64 = @floatFromInt(next);
    const held_cursor: f64 = @floatFromInt(cursor);
    try move_cursor_by(rt, holder, held_next - held_cursor);
    assert(next <= text_length(line));
}

//
// _deleteWordLeft(): deletes the word before the cursor and refreshes,
// recording the state before the edit. The deleted text is not pushed on
// the kill ring, as node's does not push it. At the start of the line
// nothing happens.
//
pub fn delete_word_left(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    if (cursor == 0) {
        return;
    }
    try before_edit(rt, holder);
    const start = word_left_index(rt, line, cursor);
    try delete_range(rt, holder, start, cursor, start);
    assert(start <= cursor);
}

//
// _deleteWordRight(): deletes the word at the cursor and refreshes,
// recording the state before the edit. The deleted text is not pushed on
// the kill ring, as node's does not push it. At the end of the line
// nothing happens.
//
pub fn delete_word_right(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    if (cursor >= text_length(line)) {
        return;
    }
    try before_edit(rt, holder);
    const end = word_right_index(rt, line, cursor, true);
    try delete_range(rt, holder, cursor, end, cursor);
    assert(end >= cursor);
}

//
// _moveCursor(dx): moves the cursor by `dx` units, cut to the line's ends,
// writing the display column difference where the cursor stays on its row
// and refreshing where it changes row, as node's does. A move of zero does
// no work, and a move that lands where the cursor stands writes nothing
// where the display column stands too, as over a combining mark.
//
pub fn move_cursor_by(rt: *Runtime, holder: Value, dx: f64) Thrown!void {
    assert(value_module.is_object(holder));
    if (dx == 0) {
        return;
    }
    const line = node_tty.field(rt, holder, "line");
    const length: f64 = @floatFromInt(text_length(line));
    const old_pos = try cursor_pos(rt, holder);
    var next = node_tty.field_number(rt, holder, "cursor") + dx;
    if (next < 0) {
        next = 0;
    }
    if (next > length) {
        next = length;
    }
    try set_line(rt, holder, line, next);
    const new_pos = try cursor_pos(rt, holder);
    if (old_pos.rows == new_pos.rows) {
        const diff = new_pos.cols - old_pos.cols;
        if (diff != 0) {
            const state = node_tty.field(rt, holder, "state");
            const output = node_tty.field(rt, holder, "output");
            _ = try node_tty.move_cursor_stream(
                rt,
                state,
                output,
                value_module.from_number(diff),
                value_module.from_number(0),
                undefined_value,
            );
        }
    } else {
        try refresh_line(rt, holder);
    }
    assert(next >= 0 and next <= length);
}

//
// Moves the cursor to `place`, cut to the line's ends, through the move
// _moveCursor makes from where the cursor stands.
//
pub fn move_cursor_to(rt: *Runtime, holder: Value, place: f64) Thrown!void {
    assert(value_module.is_object(holder));
    const cursor = node_tty.field_number(rt, holder, "cursor");
    try move_cursor_by(rt, holder, place - cursor);
    assert(value_module.is_object(holder));
}

//
// _historyPrev() and _historyNext(): where the history manager can move in
// the direction `step` names, records the state before the edit, puts the
// line the move lands on in the editor with the cursor at its end and
// refreshes, as node's do. Where it cannot move, nothing happens and no
// output is written.
//
pub fn history_step(rt: *Runtime, holder: Value, step: i32) Thrown!void {
    assert(value_module.is_object(holder));
    assert(step == 1 or step == -1);
    const history = node_tty.field(rt, holder, "history");
    const count = try node_shared.array_length(rt, history);
    const index = node_tty.field_number(rt, holder, "historyIndex");
    var can = false;
    if (step > 0) {
        can = index + 1 < @as(f64, @floatFromInt(count)) or (index == -1 and count > 0);
    } else {
        can = index > -1;
    }
    if (!can) {
        return;
    }
    try before_edit(rt, holder);
    const search = node_tty.field(rt, holder, "substringSearch");
    const line = try history_navigate(rt, holder, step, search);
    try set_line(rt, holder, line, @floatFromInt(text_length(line)));
    try refresh_line(rt, holder);
    assert(value_module.is_string(line));
}

//
// _tabComplete(lastKeypressWasTab): pauses the interface, calls the
// completer with the line up to the cursor and a callback, and resumes in
// the callback, as node's does. The callback writes a completion error
// where the completer gives one and applies the completions otherwise. A
// completer that throws throws through, with the interface left paused, as
// node's does.
//
pub fn complete_line(rt: *Runtime, holder: Value, last_was_tab: bool) Thrown!void {
    assert(value_module.is_object(holder));
    const interface = node_tty.field(rt, holder, "interface");
    _ = try node_tty.call_method(rt, interface, "pause", &.{});
    const line = node_tty.field(rt, holder, "line");
    const cursor: u32 = @intFromFloat(node_tty.field_number(rt, holder, "cursor"));
    const before = text_slice(rt, line, 0, cursor);
    const state = node_tty.field(rt, holder, "state");
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "holder", holder);
    node_tty.set_field_bool(rt, record, "lastWasTab", last_was_tab);
    const callback = node_tty.make_closure(
        rt,
        completion_callback_body,
        "",
        2,
        state,
        record,
    );
    const completer = node_tty.field(rt, holder, "completer");
    _ = try node_tty.call_value(rt, completer, interface, &.{ before, callback });
    assert(value_module.is_string(before));
}

//
// The callback a completer calls with its completions: resumes the
// interface, writes the completion error where one is given, with the
// error inspected as node's inspect gives it, and applies the completions
// otherwise.
//
pub fn completion_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const holder = node_tty.field(rt, record, "holder");
    const interface = node_tty.field(rt, holder, "interface");
    _ = try node_tty.call_method(rt, interface, "resume", &.{});
    const error_value = argument(call, 0);
    if (conversions.to_boolean(error_value)) {
        const inspected = try inspect_value(rt, error_value);
        var text = node_shared.text_value(rt, "Tab completion error: ");
        text = try text_join(rt, text, inspected);
        try write_to_output(rt, holder, text);
        return undefined_value;
    }
    const last_was_tab = node_tty.field_bool(rt, record, "lastWasTab");
    try apply_completions(rt, holder, argument(call, 1), last_was_tab);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Returns a value inspected as node's util.inspect gives it for the tab
// completion error, through the inspect function the process global or the
// util module gives where either stands, and through the value's string
// conversion otherwise. The full inspect formatting is util's work; where
// no inspect stands here the conversion is the difference this module
// reports.
//
pub fn inspect_value(rt: *Runtime, value: Value) Thrown!Value {
    const util = node_shared.read_global(rt, "util") catch {
        _ = node_tty.take_exception(rt);
        return conversions.to_string(rt, value);
    };
    const inspect = try node_tty.optional_property(rt, util, "inspect");
    if (!node_tty.is_function(inspect)) {
        return conversions.to_string(rt, value);
    }
    const made = try node_tty.call_value(rt, inspect, undefined_value, &.{value});
    if (!value_module.is_string(made)) {
        return conversions.to_string(rt, made);
    }
    assert(value_module.is_string(made));
    return made;
}


//
// Throws a TypeError with the message text given, as a plain throw of a
// TypeError in node does.
//
pub fn throw_type_error_value(rt: *Runtime, message: Value) Thrown {
    assert(value_module.is_string(message));
    const units = string.units_of(rt, message);
    if (units.latin1) |held| {
        return errors.throw_type_error(rt, held);
    }
    return errors.throw_type_error(rt, "TypeError");
}

//
// Applies a completer result, a pair of the completions and the text they
// complete, as node's tab completer does: the pair is destructured, so a
// null or undefined result throws as destructuring does; where the
// completions share a prefix past the completing text, that prefix takes
// the completing text's place before the cursor; where they share no more
// and the last keypress was tab, the completions are listed between
// carriage returns, two spaces apart, and the line refreshes; otherwise
// nothing happens, so a first tab that lists nothing and a second that
// lists are node's two steps, and a third lists again. A completing value
// that is no string takes the place of the whole text before the cursor
// and leaves the cursor at NaN, as node's arithmetic on its length does.
//
pub fn apply_completions(
    rt: *Runtime,
    holder: Value,
    result: Value,
    last_was_tab: bool,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (result == null_value or result == undefined_value) {
        var message = node_shared.text_value(rt, "Cannot destructure property '0' of '");
        if (result == null_value) {
            message = try text_join(rt, message, node_shared.text_value(rt, "object null"));
        } else {
            message = try text_join(rt, message, node_shared.text_value(rt, "undefined"));
        }
        message = try text_join(rt, message, node_shared.text_value(rt, "' as it is "));
        if (result == null_value) {
            message = try text_join(rt, message, node_shared.text_value(rt, "null."));
        } else {
            message = try text_join(rt, message, node_shared.text_value(rt, "undefined."));
        }
        return throw_type_error_value(rt, message);
    }
    var completions = undefined_value;
    var completing = undefined_value;
    if (value_module.is_object(result) or value_module.is_string(result)) {
        completions = try node_shared.property(rt, result, "0");
        completing = try node_shared.property(rt, result, "1");
    }
    if (completions == null_value or completions == undefined_value) {
        return;
    }
    const count = try completion_count(rt, completions);
    if (count == 0) {
        return;
    }
    if (completing == null_value or completing == undefined_value) {
        const message = node_shared.text_value(
            rt,
            "String.prototype.startsWith called on null or undefined",
        );
        return throw_type_error_value(rt, message);
    }
    const shared = try common_prefix(rt, completions, count);
    const shared_length = text_length(shared);
    var completing_length: ?u32 = null;
    if (value_module.is_string(completing)) {
        completing_length = text_length(completing);
    }
    var longer = false;
    if (completing_length) |held| {
        longer = shared_length > held;
    } else {
        longer = true;
    }
    if (longer) {
        try before_edit(rt, holder);
        const line = node_tty.field(rt, holder, "line");
        const cursor_number = node_tty.field_number(rt, holder, "cursor");
        var cursor: u32 = 0;
        if (cursor_number > 0 and cursor_number == cursor_number) {
            cursor = @intFromFloat(cursor_number);
        }
        var start: u32 = 0;
        if (completing_length) |held| {
            if (cursor >= held) {
                start = cursor - held;
            }
        }
        const before = text_slice(rt, line, 0, start);
        const after = text_slice(rt, line, cursor, text_length(line));
        var made = try text_join(rt, before, shared);
        made = try text_join(rt, made, after);
        var next_cursor = @as(f64, @floatFromInt(start + shared_length));
        if (completing_length == null) {
            next_cursor = std.math.nan(f64);
        }
        const at_end = start + shared_length == text_length(made);
        try set_line(rt, holder, made, next_cursor);
        const colorize = node_tty.field(rt, holder, "colorize");
        if (!at_end or completing_length == null or colorize != undefined_value) {
            try refresh_line(rt, holder);
            return;
        }
        const insert = text_slice(rt, shared, completing_length.?, shared_length);
        if (text_length(insert) > 0) {
            try write_to_output(rt, holder, insert);
        }
        return;
    }
    if (!last_was_tab) {
        return;
    }
    var listing = node_shared.text_value(rt, "\r\n");
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try completion_entry(rt, completions, index);
        if (index > 0) {
            listing = try text_join(rt, listing, node_shared.text_value(rt, "  "));
        }
        listing = try text_join(rt, listing, entry);
    }
    listing = try text_join(rt, listing, node_shared.text_value(rt, "\r\n\r\n"));
    try write_to_output(rt, holder, listing);
    try refresh_line(rt, holder);
    assert(count > 0);
}

//
// Returns how many completions a completer result holds, reading its length
// as node's array work does, or zero where it holds none.
//
pub fn completion_count(rt: *Runtime, completions: Value) Thrown!u64 {
    assert(completions != undefined_value);
    if (value_module.is_string(completions)) {
        return text_length(completions);
    }
    if (!value_module.is_object(completions)) {
        return 0;
    }
    const length = try node_shared.property(rt, completions, "length");
    if (!value_module.is_number(length)) {
        return 0;
    }
    const held = value_module.to_number_unchecked(length);
    if (!(held > 0)) {
        return 0;
    }
    assert(held > 0);
    return @intFromFloat(held);
}

//
// Returns one completion as text, converting it as node's string work
// converts it where it is no string.
//
pub fn completion_entry(rt: *Runtime, completions: Value, index: u64) Thrown!Value {
    assert(index < 1000000);
    var entry = undefined_value;
    if (value_module.is_string(completions)) {
        entry = text_slice(rt, completions, @intCast(index), @intCast(index + 1));
    } else {
        entry = try node_shared.array_at(rt, completions, index);
    }
    if (!value_module.is_string(entry)) {
        entry = try conversions.to_string(rt, entry);
    }
    assert(value_module.is_string(entry));
    return entry;
}

//
// Returns the text every completion in `completions` starts with, converting
// each as node's string work converts it.
//
pub fn common_prefix(rt: *Runtime, completions: Value, count: u64) Thrown!Value {
    assert(count > 0);
    var shared = try completion_entry(rt, completions, 0);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const entry = try completion_entry(rt, completions, index);
        var at: u32 = 0;
        const limit = @min(text_length(shared), text_length(entry));
        while (at < limit and text_unit(rt, shared, at) == text_unit(rt, entry, at)) {
            at += 1;
        }
        shared = text_slice(rt, shared, 0, at);
    }
    assert(value_module.is_string(shared));
    return shared;
}

//
// The Readline constructor: a cursor writer over a Writable stream, holding
// the sequences its methods queue until commit writes them, as node's class
// gives. A stream that is no Writable throws ERR_INVALID_ARG_TYPE naming
// stream, and an autoCommit option that is neither null nor undefined is
// validated as a boolean, as node's constructor does. A subclass prototype
// is honoured through new.target.
//
pub fn readline_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Readline");
    const stream = argument(call, 0);
    const writable = try node_shared.state_get(rt, state, "Writable");
    var valid = false;
    if (value_module.is_object(stream)) {
        valid = try operators.instance_of(rt, stream, writable);
    }
    if (!valid) {
        const expected = node_shared.text_value(rt, "Writable");
        return node_tty.throw_invalid_arg_type(rt, state, "stream", expected, stream);
    }
    var auto_commit = false;
    const options = argument(call, 1);
    const given = try node_tty.optional_property(rt, options, "autoCommit");
    if (given != null_value and given != undefined_value) {
        if (given != true_value and given != false_value) {
            const expected = node_shared.text_value(rt, "boolean");
            return node_tty.throw_invalid_arg_type(
                rt,
                state,
                "options.autoCommit",
                expected,
                given,
            );
        }
        auto_commit = given == true_value;
    }
    const constructor = try node_shared.state_get(rt, state, "Readline");
    const class_prototype = try node_shared.property(rt, constructor, "prototype");
    var prototype = class_prototype;
    if (call.new_target != undefined_value) {
        prototype = try node_shared.prototype_from_new_target(rt, call, class_prototype);
    }
    const made = object.create_object(rt, prototype);
    const holder = node_tty.make_record(rt);
    node_tty.set_field(rt, holder, "state", state);
    node_tty.set_field(rt, holder, "stream", stream);
    node_tty.set_field(rt, holder, "queue", node_shared.make_array(rt));
    node_tty.set_field_bool(rt, holder, "autoCommit", auto_commit);
    const holders = try state_weak_map(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder of the Readline `this` is, or throws ERR_INVALID_THIS
// where the shared state's WeakMap holds no holder for it, as a private
// field read does in node, with jsn's error in its place.
//
pub fn readline_holder_of_this(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    return node_shared.instance_state(rt, state, "holders", this, "Readline");
}

//
// Queues a cursor sequence on a Readline, or writes it on the next tick
// where autoCommit stands, as node's methods do with each sequence they
// make.
//
pub fn queue_sequence(rt: *Runtime, holder: Value, text: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_string(text));
    if (node_tty.field_bool(rt, holder, "autoCommit")) {
        const state = node_tty.field(rt, holder, "state");
        const record = node_tty.make_record(rt);
        node_tty.set_field(rt, record, "holder", holder);
        node_tty.set_field(rt, record, "text", text);
        const write = node_tty.make_closure(rt, auto_commit_body, "", 0, state, record);
        const process = try node_shared.read_global(rt, "process");
        _ = try node_tty.call_method(rt, process, "nextTick", &.{write});
        return;
    }
    const queue = node_tty.field(rt, holder, "queue");
    _ = try node_shared.array_push(rt, queue, text);
    assert(value_module.is_object(queue));
}

//
// The next-tick write an autoCommit Readline queues for one sequence.
//
pub fn auto_commit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const holder = node_tty.field(rt, record, "holder");
    const stream = node_tty.field(rt, holder, "stream");
    const text = node_tty.field(rt, record, "text");
    _ = try node_tty.call_method(rt, stream, "write", &.{text});
    assert(value_module.is_string(text));
    return undefined_value;
}

//
// Validates an integer argument as node's validateInteger does, throwing
// its errors where the value is no integer in range, for the Readline
// methods whose arguments node validates that way.
//
pub fn validate_integer(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    given: Value,
    low: f64,
    high: f64,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    if (!node_tty.is_integer_in_range(given, low, high)) {
        return node_tty.throw_invalid_integer(rt, state, name, given, low, high);
    }
    assert(value_module.is_number(given));
}

//
// Readline cursorTo(x, y): validates x as an integer and y as one where it
// is neither null nor undefined, queues the cursorTo sequence and gives the
// Readline back, as node's does.
//
pub fn readline_cursor_to_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try readline_holder_of_this(rt, state, call.this);
    const x = argument(call, 0);
    const y = argument(call, 1);
    try validate_integer(rt, state, "x", x, -9007199254740991, 9007199254740991);
    var row: ?f64 = null;
    if (y != null_value and y != undefined_value) {
        try validate_integer(rt, state, "y", y, -9007199254740991, 9007199254740991);
        row = value_module.to_number_unchecked(y);
    }
    const column = value_module.to_number_unchecked(x);
    var buffer: [128]u8 = undefined;
    const length = node_tty.cursor_to_sequence(&buffer, column, row);
    const text = node_shared.text_value(rt, buffer[0..length]);
    try queue_sequence(rt, holder, text);
    assert(value_module.is_object(holder));
    return call.this;
}


//
// Writes the moveCursor sequence for `dx` columns and `dy` rows into `buffer`
// and returns its length: a C or D sequence for a nonzero `dx`, then a B or A
// sequence for a nonzero `dy`, as node's moveCursor writes them for the
// Readline class, whose arguments are validated integers first.
//
pub fn move_cursor_sequence(buffer: []u8, dx: f64, dy: f64) u32 {
    assert(buffer.len >= 64);
    var length: u32 = 0;
    if (dx > 0) {
        length = node_tty.append_text(buffer, length, "\x1b[");
        length = node_tty.append_number_text(buffer, length, dx);
        length = node_tty.append_text(buffer, length, "C");
    }
    if (dx < 0) {
        length = node_tty.append_text(buffer, length, "\x1b[");
        length = node_tty.append_number_text(buffer, length, -dx);
        length = node_tty.append_text(buffer, length, "D");
    }
    if (dy > 0) {
        length = node_tty.append_text(buffer, length, "\x1b[");
        length = node_tty.append_number_text(buffer, length, dy);
        length = node_tty.append_text(buffer, length, "B");
    }
    if (dy < 0) {
        length = node_tty.append_text(buffer, length, "\x1b[");
        length = node_tty.append_number_text(buffer, length, -dy);
        length = node_tty.append_text(buffer, length, "A");
    }
    assert(length <= buffer.len);
    return length;
}

//
// Writes the clearLine sequence for direction `dir` into `buffer` and returns
// its length: ESC [ 1 K to the left of the cursor, ESC [ 0 K to the right and
// ESC [ 2 K for the whole line, as node's clearLine chooses by the sign of
// `dir` for the Readline class, whose argument is a validated integer first.
//
pub fn clear_line_sequence(buffer: []u8, dir: f64) u32 {
    assert(buffer.len >= 8);
    if (dir < 0) {
        return node_tty.append_text(buffer, 0, "\x1b[1K");
    }
    if (dir > 0) {
        return node_tty.append_text(buffer, 0, "\x1b[0K");
    }
    return node_tty.append_text(buffer, 0, "\x1b[2K");
}

//
// Readline moveCursor(dx, dy): where either move is truthy, validates both
// as integers and queues the moveCursor sequence, and otherwise does no
// work, giving the Readline back either way, as node's does.
//
pub fn readline_move_cursor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try readline_holder_of_this(rt, state, call.this);
    const dx = argument(call, 0);
    const dy = argument(call, 1);
    if (conversions.to_boolean(dx) or conversions.to_boolean(dy)) {
        try validate_integer(rt, state, "dx", dx, -9007199254740991, 9007199254740991);
        try validate_integer(rt, state, "dy", dy, -9007199254740991, 9007199254740991);
        var buffer: [128]u8 = undefined;
        const length = move_cursor_sequence(
            &buffer,
            value_module.to_number_unchecked(dx),
            value_module.to_number_unchecked(dy),
        );
        const text = node_shared.text_value(rt, buffer[0..length]);
        try queue_sequence(rt, holder, text);
    }
    assert(value_module.is_object(holder));
    return call.this;
}

//
// Readline clearLine(dir): validates dir as an integer from -1 to 1, queues
// the clearLine sequence and gives the Readline back, as node's does.
//
pub fn readline_clear_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try readline_holder_of_this(rt, state, call.this);
    const dir = argument(call, 0);
    try validate_integer(rt, state, "dir", dir, -1, 1);
    var buffer: [64]u8 = undefined;
    const length = clear_line_sequence(
        &buffer,
        value_module.to_number_unchecked(dir),
    );
    const text = node_shared.text_value(rt, buffer[0..length]);
    try queue_sequence(rt, holder, text);
    assert(value_module.is_object(holder));
    return call.this;
}

//
// Readline clearScreenDown(): queues the clearScreenDown sequence and gives
// the Readline back, as node's does.
//
pub fn readline_clear_screen_down_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try readline_holder_of_this(rt, state, call.this);
    var buffer: [64]u8 = undefined;
    const length = node_tty.clear_screen_down_sequence(&buffer);
    const text = node_shared.text_value(rt, buffer[0..length]);
    try queue_sequence(rt, holder, text);
    assert(value_module.is_object(holder));
    return call.this;
}

//
// Readline commit(): writes the queued sequences joined into one string to
// the stream with the promise's resolve function as the write callback, and
// clears the queue at once, as node's commit does. The promise resolves
// with the callback's argument, the error a failed write gives it among
// them, rather than rejecting. A write that throws in the executor rejects
// the promise, as a promise executor's throw does.
//
pub fn readline_commit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try readline_holder_of_this(rt, state, call.this);
    const capability = try make_promise_capability(rt);
    readline_commit_start(rt, holder, capability) catch {
        const thrown = node_tty.take_exception(rt);
        _ = try node_tty.call_value(rt, capability.reject, undefined_value, &.{thrown});
    };
    assert(value_module.is_object(capability.promise));
    return capability.promise;
}

//
// The executor work of a Readline commit, whose throw the caller turns into
// the promise's rejection.
//
pub fn readline_commit_start(
    rt: *Runtime,
    holder: Value,
    capability: promise.Capability,
) Thrown!void {
    assert(value_module.is_object(holder));
    const queue = node_tty.field(rt, holder, "queue");
    var text = node_shared.text_value(rt, "");
    const count = try node_shared.array_length(rt, queue);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, queue, index);
        if (value_module.is_string(entry)) {
            text = try text_join(rt, text, entry);
        }
    }
    const stream = node_tty.field(rt, holder, "stream");
    _ = try node_tty.call_method(rt, stream, "write", &.{ text, capability.resolve });
    node_tty.set_field(rt, holder, "queue", node_shared.make_array(rt));
    assert(value_module.is_string(text));
}

//
// Readline rollback(): drops the queued sequences and gives the Readline
// back, as node's rollback does.
//
pub fn readline_rollback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try readline_holder_of_this(rt, state, call.this);
    node_tty.set_field(rt, holder, "queue", node_shared.make_array(rt));
    assert(value_module.is_object(holder));
    return call.this;
}

//
// A legacy accessor's getter: the holder field it was made for, where the
// receiver is an interface. The field name sits in the function's third
// slot, as the interface history accessors hold theirs.
//
pub fn legacy_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    const name = holder_field_name(rt, call);
    assert(name.len > 0);
    const value = node_tty.field(rt, holder, name);
    assert(value != value_module.empty_value);
    return value;
}

//
// A legacy accessor's setter: stores the value in the holder field it was
// made for, where the receiver is an interface.
//
pub fn legacy_setter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    const name = holder_field_name(rt, call);
    assert(name.len > 0);
    node_tty.set_field(rt, holder, name, argument(call, 0));
    assert(node_tty.field(rt, holder, name) == argument(call, 0));
    return undefined_value;
}

//
// _setRawMode(mode): puts the input in or out of raw mode where it gives
// setRawMode and gives whether it was in raw mode, as node's does.
//
pub fn legacy_set_raw_mode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const was = try set_raw_mode(rt, holder, argument(call, 0));
    assert(was != value_module.empty_value);
    return was;
}

//
// _onLine(line): delivers the line to a waiting question or as a line
// event, as node's does.
//
pub fn legacy_on_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try on_line(rt, holder, argument(call, 0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _writeToOutput(stringToWrite): validates and writes the text to the
// output, as node's does.
//
pub fn legacy_write_to_output_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try write_to_output(rt, holder, argument(call, 0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _addHistory(): adds the line being edited to the history and gives it
// back, as node's does through its history manager.
//
pub fn legacy_add_history_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const line = node_tty.field(rt, holder, "line");
    try add_history(rt, holder, line);
    assert(value_module.is_string(line));
    return line;
}

//
// _refreshLine(): writes the prompt and line being edited afresh, as node's
// does.
//
pub fn legacy_refresh_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try refresh_line(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _normalWrite(chunk): decodes the chunk and splits it into lines, as
// node's does.
//
pub fn legacy_normal_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try normal_write(rt, holder, argument(call, 0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _insertString(text): inserts the text at the cursor, as node's does. A
// value that is no string converts as the addition in node converts it.
//
pub fn legacy_insert_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    var text = argument(call, 0);
    if (!value_module.is_string(text)) {
        text = try conversions.to_string(rt, text);
    }
    try insert_text(rt, holder, text);
    assert(value_module.is_string(text));
    return undefined_value;
}

//
// _tabComplete(lastKeypressWasTab): pauses, calls the completer and
// resumes in its callback, as node's does.
//
pub fn legacy_tab_complete_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try complete_line(rt, holder, conversions.to_boolean(argument(call, 0)));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _wordLeft(): moves the cursor a word to the left, as node's does.
//
pub fn legacy_word_left_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try move_word(rt, holder, -1);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _wordRight(): moves the cursor a word to the right, as node's does.
//
pub fn legacy_word_right_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try move_word(rt, holder, 1);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _deleteLeft(): deletes the character before the cursor, as node's does.
//
pub fn legacy_delete_left_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try delete_left(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _deleteRight(): deletes the character at the cursor, as node's does.
//
pub fn legacy_delete_right_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try delete_right(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _deleteWordLeft(): deletes the word before the cursor, as node's does.
//
pub fn legacy_delete_word_left_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try delete_word_left(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _deleteWordRight(): deletes the word at the cursor, as node's does.
//
pub fn legacy_delete_word_right_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try delete_word_right(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _deleteLineLeft(): deletes to the start of the line, as node's does.
//
pub fn legacy_delete_line_left_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try delete_to_start(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _deleteLineRight(): deletes to the end of the line, as node's does.
//
pub fn legacy_delete_line_right_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try delete_to_end(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _line(): adds the line to the history, clears it and delivers it, as
// node's does.
//
pub fn legacy_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try submit_line(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _historyNext(): moves to the newer history entry, as node's does.
//
pub fn legacy_history_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try history_step(rt, holder, -1);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _historyPrev(): moves to the older history entry, as node's does.
//
pub fn legacy_history_prev_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    try history_step(rt, holder, 1);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _getDisplayPos(text): the column and row the text ends at, as node's
// gives. A value that is no string converts as node's string work converts
// it.
//
pub fn legacy_get_display_pos_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    var text = argument(call, 0);
    if (!value_module.is_string(text)) {
        text = try conversions.to_string(rt, text);
    }
    const pos = try display_pos(rt, holder, text);
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "cols", value_module.from_number(pos.cols));
    try node_shared.set_property(rt, made, "rows", value_module.from_number(pos.rows));
    assert(value_module.is_object(made));
    return made;
}

//
// _moveCursor(dx): moves the cursor by the units given, as node's does. A
// value that is no number converts as the addition in node converts it.
//
pub fn legacy_move_cursor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    try sync_from_interface(rt, holder);
    const dx = try conversions.to_number(rt, argument(call, 0));
    try move_cursor_by(rt, holder, dx);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// _ttyWrite(data, key): handles one key as node's terminal handler does,
// or the dumb handler where the terminal is dumb.
//
pub fn legacy_tty_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_this(rt, state, call.this);
    const key = try key_from_object(rt, argument(call, 0), argument(call, 1));
    try handle_key(rt, holder, key);
    assert(value_module.is_object(holder));
    return undefined_value;
}

test {
    _ = @import("node-readline.test.zig");
}
