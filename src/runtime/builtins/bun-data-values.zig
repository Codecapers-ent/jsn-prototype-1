//
// Turns the tree of plain values that the YAML, JSON5 and JSONC parsers fill (bun-data-tree.zig)
// into JavaScript values, as ParserCtx::to_js of Bun 1.4.5's src/runtime/api/YAMLObject.rs does.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const data_tree = @import("bun-data-tree.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A property that waits until every value is made, by the nodes of its object, key and value. Its
// key is a collection, whose conversion to a string runs JavaScript, or it comes after one that is.
//
pub const PendingProperty = struct {
    object: u32,
    key: u32,
    value: u32,
};

//
// The values made so far of one tree.
//
pub const Maker = struct {
    rt: *Runtime,
    tree: *const data_tree.Tree,

    //
    // The array or object made of each node, or undefined, which is a root of the collector.
    //
    made: []Value,
    pending: std.ArrayList(PendingProperty),
};

//
// Returns the JavaScript value of the node `root`. Two places that name one collection get one
// object.
//
pub fn value_of_tree(rt: *Runtime, tree: *const data_tree.Tree, root: u32) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const made = gpa.alloc(Value, tree.nodes.items.len) catch node_url.out_of_memory(rt);
    defer gpa.free(made);
    @memset(made, undefined_value);
    var maker: Maker = .{
        .rt = rt,
        .tree = tree,
        .made = made,
        .pending = .empty,
    };
    defer maker.pending.deinit(gpa);
    runtime_state.root_values(rt, &maker.made);
    defer runtime_state.unroot_values(rt, &maker.made);
    const result = try value_of_node(&maker, root);
    for (maker.pending.items) |property| {
        try define_property(&maker, property);
    }
    return result;
}

//
// Returns the value of one node, making it when it is not made yet.
//
pub fn value_of_node(maker: *Maker, index: u32) Thrown!Value {
    const rt = maker.rt;
    switch (maker.tree.nodes.items[index]) {
        .null => return value_module.null_value,
        .boolean => |value| return value_module.from_boolean(value),
        .number => |value| return value_module.from_number(value),
        .text => |text| return string.string_from_wtf8(rt, text),
        .array => |items| {
            if (maker.made[index] != undefined_value) {
                return maker.made[index];
            }
            try object.enter_native(rt);
            defer object.leave_native(rt);
            const made = array.create_array(rt, items.items.len);
            maker.made[index] = made;
            for (items.items) |item| {
                array.append(rt, made, try value_of_node(maker, item));
            }
            return made;
        },
        .object => |properties| {
            if (maker.made[index] != undefined_value) {
                return maker.made[index];
            }
            try object.enter_native(rt);
            defer object.leave_native(rt);
            const made = object.create_plain_object(rt);
            maker.made[index] = made;
            try fill_object(maker, index, properties.items);
            return made;
        },
    }
}

//
// Defines the properties of the object made of the node `index`. Those after the first that waits
// wait too, so they are defined in the order they are written in.
//
pub fn fill_object(
    maker: *Maker,
    index: u32,
    properties: []const data_tree.Property,
) Thrown!void {
    const gpa = node_url.allocator_of(maker.rt);
    var is_pending = false;
    for (properties) |property| {
        const waiting: PendingProperty = .{
            .object = index,
            .key = property.key,
            .value = property.value,
        };
        const key = maker.tree.nodes.items[property.key];
        is_pending = is_pending or key == .array or key == .object;
        if (!is_pending) {
            try define_property(maker, waiting);
            continue;
        }
        _ = try value_of_node(maker, property.key);
        _ = try value_of_node(maker, property.value);
        maker.pending.append(gpa, waiting) catch node_url.out_of_memory(maker.rt);
    }
}

//
// Makes a property's value and defines the property, in place of one with the same key.
//
pub fn define_property(maker: *Maker, property: PendingProperty) Thrown!void {
    const rt = maker.rt;
    const value = try value_of_node(maker, property.value);
    const key = try conversions.to_property_key(rt, try value_of_node(maker, property.key));
    const target = maker.made[property.object];
    try object.create_data_property_or_throw(rt, target, key, value);
}
