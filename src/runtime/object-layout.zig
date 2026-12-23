//
// Lays out the cells of objects and of the tables objects keep: every object starts with the
// four words of Object (header, prototype, property table, elements), and each object class
// adds 64-bit words after them. The collector traces the four words precisely and the class's
// words conservatively, so a new class only needs its words to be values, raw heap pointers or
// integers. A class that holds something else, such as a coroutine, adds its tracing to
// trace_object and its clean-up to finalize_object. New built-in areas add their classes to
// ObjectClass.
//

const std = @import("std");
const coroutine = @import("coroutine.zig");
const gc = @import("gc.zig");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CellHeader = heap_module.CellHeader;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The class of an object, in its cell header, which picks its internal methods and its layout.
//
pub const ObjectClass = enum(u8) {
    ordinary,
    array,
    function,
    bound_function,
    @"error",
    boolean_wrapper,
    number_wrapper,
    string_wrapper,
    symbol_wrapper,
    bigint_wrapper,
    arguments,
    promise,
    promise_reaction,
    generator,
    async_generator,
    async_function,
    array_iterator,
    iterator_record,
    for_in_iterator,
    async_from_sync_iterator,
    module_namespace,
    return_completion,
    proxy,
    map,
    set,
    weak_map,
    weak_set,
    weak_ref,
    finalization_registry,
    date,
    regexp,
    array_buffer,
    typed_array,
    data_view,
    timeout,
    immediate,
    string_iterator,
    map_iterator,
    set_iterator,
    iterator_helper,
    wrap_for_valid_iterator,
    regexp_string_iterator,
    raw_json,
    disposable_stack,
    async_disposable_stack,
    intl_collator,
    intl_date_time_format,
    intl_list_format,
    intl_locale,
    intl_number_format,
    intl_plural_rules,
    intl_relative_time_format,
    intl_duration_format,
    intl_display_names,
    intl_segmenter,
    intl_segments,
    intl_segment_iterator,
    temporal_duration,
    temporal_instant,
    temporal_plain_date,
    temporal_plain_time,
    temporal_plain_date_time,
    temporal_plain_year_month,
    temporal_plain_month_day,
    temporal_zoned_date_time,
    web_storage,
    native_resource,
};

//
// The object flag bits, in the header's flags.
//
pub const object_flag = struct {
    //
    // New properties can be added.
    //
    pub const extensible: u32 = 1 << 0;

    //
    // The object has [[Call]].
    //
    pub const callable: u32 = 1 << 1;

    //
    // The object has [[Construct]].
    //
    pub const constructor: u32 = 1 << 2;

    //
    // The function is a class constructor, which throws when called without `new`.
    //
    pub const class_constructor: u32 = 1 << 3;

    //
    // The class constructor is derived: it gets `this` from super().
    //
    pub const derived: u32 = 1 << 4;

    //
    // The array keeps its elements in its dense elements array; when clear, every element is a
    // property of the property table.
    //
    pub const dense_elements: u32 = 1 << 5;

    //
    // The array's length is not writable.
    //
    pub const length_read_only: u32 = 1 << 6;

    //
    // The function is a native built-in function.
    //
    pub const native: u32 = 1 << 7;

    //
    // The object is an HTML-style document.all: never set by this runtime, kept for typeof.
    //
    pub const reserved: u32 = 1 << 8;
};

//
// The words every object starts with.
//
pub const Object = extern struct {
    //
    // The cell header: kind object, the class and the flags.
    //
    header: CellHeader,

    //
    // The [[Prototype]]: an object value or null.
    //
    prototype: Value,

    //
    // The address of the property table cell, or 0 when the object has no properties yet.
    //
    properties: u64,

    //
    // The address of the dense elements value array of an array or arguments object, or 0.
    //
    elements: u64,
};

//
// An Array exotic object.
//
pub const ArrayObject = extern struct {
    object: Object,

    //
    // The array's length, an integer below 2^32.
    //
    length: u64,
};

//
// An ordinary or native function object.
//
pub const FunctionObject = extern struct {
    object: Object,

    //
    // The address of the machine code: a compiled function or a native built-in.
    //
    code: u64,

    //
    // The address of the compiled function's FunctionInfo, or 0 for a native built-in.
    //
    info: u64,

    //
    // The raw pointer of the environment the closure captured, or 0.
    //
    environment: u64,

    //
    // The object `super` looks up from, or undefined.
    //
    home_object: Value,

    //
    // A class constructor's field initializer function, or undefined.
    //
    field_initializer: Value,

    //
    // Values a native built-in keeps: a promise resolving function's promise and its shared
    // already-resolved record, for example.
    //
    slots: [3]Value,
};

//
// An arguments object. A mapped one, the arguments object of a non-strict function with a
// simple parameter list, ties its indexes to the function's parameters through `environment`
// and `map`, as arguments-object.zig explains. An unmapped one has 0 in all three.
//
pub const ArgumentsObject = extern struct {
    object: Object,

    //
    // The environment that holds the function's parameters, or 0.
    //
    environment: u64,

    //
    // The address of a value array with, for each index below map_length, the environment
    // index of the parameter that index maps as a number, or undefined once the index no longer
    // maps one, or 0.
    //
    map: u64,

    //
    // How many indexes the map covers: the fewer of the arguments and the parameters.
    //
    map_length: u64,
};

//
// A bound function exotic object.
//
pub const BoundFunctionObject = extern struct {
    object: Object,

    //
    // The function called.
    //
    target: Value,

    //
    // The `this` it is called with.
    //
    bound_this: Value,

    //
    // The address of the value array of the bound arguments, or 0.
    //
    bound_arguments: u64,

    //
    // How many bound arguments there are.
    //
    bound_argument_count: u64,
};

//
// An object that wraps a primitive: Boolean, Number, String, Symbol and BigInt objects.
//
pub const WrapperObject = extern struct {
    object: Object,

    //
    // The primitive value.
    //
    primitive: Value,
};

//
// A promise.
//
pub const PromiseObject = extern struct {
    object: Object,

    //
    // promise_state: pending, fulfilled or rejected.
    //
    state: u64,

    //
    // The fulfillment value or the rejection reason.
    //
    result: Value,

    //
    // The address of the value array of reactions waiting on the promise, in order, or 0.
    //
    reactions: u64,

    //
    // How many reactions the array holds.
    //
    reaction_count: u64,

    //
    // 1 once a handler was added, so a rejection is not reported as unhandled.
    //
    is_handled: u64,

    //
    // The promise's async id and the id that triggered it, for node:async_hooks.
    //
    async_id: i64,
    async_trigger_id: i64,
};

//
// The states of a promise.
//
pub const promise_state = struct {
    pub const pending: u64 = 0;
    pub const fulfilled: u64 = 1;
    pub const rejected: u64 = 2;
};

//
// A PromiseReaction record: what to run when a promise settles.
//
pub const PromiseReactionObject = extern struct {
    object: Object,

    //
    // The capability's promise to resolve with the handler's result, or undefined.
    //
    capability_promise: Value,

    //
    // The capability's resolve function, or undefined.
    //
    capability_resolve: Value,

    //
    // The capability's reject function, or undefined.
    //
    capability_reject: Value,

    //
    // reaction_type: fulfill or reject.
    //
    reaction_type: u64,

    //
    // The handler function, or undefined for the default pass-through.
    //
    handler: Value,

    //
    // For an await reaction, the address of the suspended coroutine's state object; else 0.
    //
    awaiting: Value,

    //
    // The async context captured where the reaction was registered, which the
    // handler or the resumed coroutine runs in.
    //
    async_context: Value,

    //
    // The derived promise's async id and the source promise's id that triggered it.
    //
    async_id: i64,
    async_trigger_id: i64,
};

//
// The reaction types.
//
pub const reaction_type = struct {
    pub const fulfill: u64 = 0;
    pub const reject: u64 = 1;
};

//
// The state of a generator, an async generator or an async function call: the coroutine its
// body runs on and the call it was made with.
//
//
// An object that owns memory outside the heap for a built-in, such as a hash's state or an HTTP
// parser, made and read by native-resource.zig. The program never sees one: a built-in keeps it
// in a hidden record. The collector frees the memory when it frees the object, and the runtime
// frees every one still live when it is destroyed, so no memory is left behind.
//
pub const NativeResourceObject = extern struct {
    object: Object,

    //
    // The address of the memory, or 0 once it was released.
    //
    pointer: u64,

    //
    // The address of the function that frees the memory: fn (*Runtime, u64) void.
    //
    release: u64,
};

pub const CoroutineObject = extern struct {
    object: Object,

    //
    // The address of the coroutine.Coroutine, or 0 before it starts and after it ends.
    //
    coroutine: u64,

    //
    // generator_state.
    //
    state: u64,

    //
    // The function called.
    //
    function: Value,

    //
    // The `this` of the call.
    //
    this: Value,

    //
    // The address of the value array of the call's arguments, or 0.
    //
    arguments: u64,

    //
    // How many arguments there are.
    //
    argument_count: u64,

    //
    // The async function's or async generator's promise, or the current request's promise.
    //
    promise: Value,

    //
    // The async generator's queue of requests: the address of a value array, or 0.
    //
    queue: u64,

    //
    // How many requests the queue holds.
    //
    queue_count: u64,

    //
    // The value passed in by the resumer, and back out by the body.
    //
    transfer: Value,

    //
    // transfer_kind of the transfer: a normal value, a throw or a return.
    //
    transfer_kind: u64,
};

//
// The states of a generator or async function.
//
pub const generator_state = struct {
    pub const suspended_start: u64 = 0;
    pub const suspended_yield: u64 = 1;
    pub const executing: u64 = 2;
    pub const completed: u64 = 3;
    pub const awaiting_return: u64 = 4;
    //
    // A generator or async generator whose parameters are not simple, while its call runs them
    // on its coroutine up to jsn_generator_start (EvaluateGeneratorBody's
    // FunctionDeclarationInstantiation, before the object is returned).
    //
    pub const starting: u64 = 5;
};

//
// The kinds of value passed between a coroutine and its resumer: a normal value, a throw, a
// return, or (from yield* in a generator) an inner iterator result passed on as it is.
//
pub const transfer_kind = struct {
    pub const normal: u64 = 0;
    pub const throw: u64 = 1;
    pub const @"return": u64 = 2;
    pub const iterator_result: u64 = 3;
};

//
// An array iterator: %ArrayIteratorPrototype%'s objects.
//
pub const ArrayIteratorObject = extern struct {
    object: Object,

    //
    // The array or array-like iterated, or undefined once done.
    //
    iterated: Value,

    //
    // The next index.
    //
    index: u64,

    //
    // iteration_kind: keys, values or entries.
    //
    kind: u64,
};

//
// What an iterator yields.
//
pub const iteration_kind = struct {
    pub const keys: u64 = 0;
    pub const values: u64 = 1;
    pub const entries: u64 = 2;
};

//
// An iterator record jsn_get_iterator returns to compiled code: the iterator, its next method
// and whether it is done, or for an array whose iteration cannot be observed, the array and the
// next index.
//
pub const IteratorRecordObject = extern struct {
    object: Object,

    //
    // The iterator object, or the array of the fast path.
    //
    iterator: Value,

    //
    // The next method, or undefined on the fast path.
    //
    next_method: Value,

    //
    // 1 once the iterator is done.
    //
    done: u64,

    //
    // 1 for the array fast path.
    //
    fast_array: u64,

    //
    // The next index of the fast path.
    //
    index: u64,

    //
    // 1 for an async iterator record, whose step awaits.
    //
    is_async: u64,
};

//
// The state of a for-in loop: the keys to visit and the object they were taken from.
//
pub const ForInIteratorObject = extern struct {
    object: Object,

    //
    // The object whose prototype chain is enumerated.
    //
    target: Value,

    //
    // The address of the value array of the keys collected, or 0.
    //
    keys: u64,

    //
    // How many keys were collected.
    //
    key_count: u64,

    //
    // The next key's index.
    //
    index: u64,
};

//
// A module namespace exotic object.
//
pub const ModuleNamespaceObject = extern struct {
    object: Object,

    //
    // The module's index in the program.
    //
    module_index: u64,

    //
    // The address of the value array of the export names, sorted, or 0.
    //
    names: u64,

    //
    // How many names there are.
    //
    name_count: u64,

    //
    // 0 for an ordinary namespace. For the namespace `require` gives for an ES module with a
    // default export, one more than the position among the names of "__esModule", a name the
    // module does not export whose value is always true.
    //
    es_module_marker: u64,
};

//
// The value a finally block saves when the completion it runs for is a generator's return:
// jsn_catch_completion returns one, and jsn_rethrow restores the return completion from it.
//
pub const ReturnCompletionObject = extern struct {
    object: Object,

    //
    // The value returned.
    //
    value: Value,
};

//
// A RegExp object: its pattern and flags as strings (lastIndex is an own property).
//
pub const RegExpObject = extern struct {
    object: Object,

    //
    // The pattern's source text.
    //
    source: Value,

    //
    // The flags, as their letters.
    //
    flags: Value,
};

//
// A Timeout object of setTimeout and setInterval, or an Immediate of setImmediate.
//
pub const TimerObject = extern struct {
    object: Object,

    //
    // The timer's id as a number, what the object converts to.
    //
    id: Value,

    //
    // The index of the timer's slot in Runtime.timer_slots, or of the immediate in
    // Runtime.immediates.
    //
    slot: u64,
};

//
// The layout of a Map or Set: its entries in insertion order as key and value pairs in a value
// array (a deleted entry's key is EMPTY), with a hash index the collection keeps for lookups.
//
pub const CollectionObject = extern struct {
    object: Object,

    //
    // The value array of entry pairs.
    //
    entries: u64,

    //
    // The number of pairs written, deleted ones included.
    //
    used: u64,

    //
    // The number of live entries.
    //
    size: u64,

    //
    // A byte array cell of the collection's hash index, or 0 while it has none.
    //
    index: u64,
};

//
// The words of a property table cell before its entries: header, counts and capacities.
//
pub const property_table_header_words: u64 = 3;

//
// The words of one property table entry: key, value or getter, setter, attributes.
//
pub const property_entry_words: u64 = 4;

//
// Returns how many words of a property table cell hold its counts and entries, which the
// collector traces.
//
pub fn property_table_word_count(cell: u64) u64 {
    const words: [*]const u64 = @ptrFromInt(cell);
    const capacity = words[2] & 0xFFFF_FFFF;
    return property_table_header_words + capacity * property_entry_words;
}

//
// Returns how many values a value array cell holds.
//
pub fn value_array_capacity(cell: u64) u64 {
    const words: [*]const u64 = @ptrFromInt(cell);
    const header: *const CellHeader = @ptrFromInt(cell);
    assert(header.kind == .value_array);
    return words[1];
}

//
// Returns the object at an object value's address.
//
pub fn object_of(value: Value) *Object {
    assert(value_module.is_object(value));
    const object: *Object = @ptrFromInt(value_module.pointer_of(value));
    assert(object.header.kind == .object);
    return object;
}

//
// Returns the class of an object value.
//
pub fn class_of(value: Value) ObjectClass {
    return @enumFromInt(object_of(value).header.class);
}

//
// Returns whether an object value is of a class.
//
pub fn is_class(value: Value, class: ObjectClass) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return class_of(value) == class;
}

//
// Returns an object value's cell as a class-specific layout.
//
pub fn layout_of(comptime Layout: type, value: Value) *Layout {
    const object = object_of(value);
    return @ptrCast(@alignCast(object));
}

//
// Returns the value of an object's cell address.
//
pub fn value_of_object(object: *const Object) Value {
    return value_module.from_pointer(value_module.tag_object, @intFromPtr(object));
}

//
// Marks the cells an object points to: the four common words precisely, then the class's
// words, and for a coroutine object the stack of its suspended coroutine.
//
pub fn trace_object(rt: *Runtime, mark_stack: *gc.MarkStack, cell: u64) void {
    const object: *const Object = @ptrFromInt(cell);
    const words: [*]const u64 = @ptrFromInt(cell);
    gc.mark_word(rt, mark_stack, object.prototype);
    if (object.properties != 0) {
        gc.mark_cell(rt, mark_stack, object.properties);
    }
    if (object.elements != 0) {
        gc.mark_cell(rt, mark_stack, object.elements);
    }
    const class: ObjectClass = @enumFromInt(object.header.class);
    switch (class) {
        .weak_map, .weak_set, .weak_ref, .finalization_registry => {
            gc.trace_weak_object(rt, mark_stack, cell);
            return;
        },
        else => {},
    }
    const word_count = heap_module.size_of_cell(&rt.heap, cell) / 8;
    gc.scan_words(rt, mark_stack, words[0..word_count][4..]);
    switch (class) {
        .generator, .async_generator, .async_function => {
            const state: *const CoroutineObject = @ptrFromInt(cell);
            if (state.coroutine != 0) {
                coroutine.scan_suspended_stack(rt, mark_stack, state.coroutine);
            }
        },
        else => {},
    }
}

//
// Gives back what a dead object holds outside the heap: a coroutine object's stack, or a native
// resource's memory.
//
pub fn finalize_object(rt: *Runtime, cell: u64) void {
    const object: *const Object = @ptrFromInt(cell);
    const class: ObjectClass = @enumFromInt(object.header.class);
    switch (class) {
        .generator, .async_generator, .async_function => {
            const state: *CoroutineObject = @ptrFromInt(cell);
            if (state.coroutine != 0) {
                coroutine.release_coroutine(rt, state.coroutine);
                state.coroutine = 0;
            }
        },
        .native_resource => {
            const resource: *NativeResourceObject = @ptrFromInt(cell);
            if (resource.pointer != 0) {
                const release: *const fn (*Runtime, u64) void = @ptrFromInt(resource.release);
                const pointer = resource.pointer;
                resource.pointer = 0;
                release(rt, pointer);
            }
        },
        else => {},
    }
}

test {
    _ = @import("object-layout.test.zig");
}
