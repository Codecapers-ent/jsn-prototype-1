//
// Tests lower-classes.zig: class definitions with private names, fields, accessors, static
// methods and a heritage, lowered as whole programs.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;

test "a derived class with private names, a getter, a static method and super lowers in order" {
    try expect_calls_in_order(
        "class Animal { #name; constructor(name) { this.#name = name; }" ++
            " get name() { return this.#name; } static make() { return new Animal(\"a\"); } }\n" ++
            "class Dog extends Animal { speak() { return super.name + \"!\"; } }\n" ++
            "console.log(new Dog(\"d\").speak());\n",
        &.{
            "jsn_environment_create", "jsn_private_name_create", "jsn_class_create",
            "jsn_define_method",      "jsn_define_method",       "jsn_class_set_field_initializer",
            "jsn_class_create",       "jsn_define_method",       "jsn_construct",
            "jsn_call",               "jsn_private_set",         "jsn_private_get",
            "jsn_throw_uninitialized", "jsn_construct",          "jsn_private_define",
            "jsn_function_home_object", "jsn_get_super_property",
        },
    );
}

test "a static method reads the class binding through a TDZ check that passes once defined" {
    try expect_calls_in_order(
        "class Animal { static make() { return new Animal(\"a\"); } }\n",
        &.{ "jsn_class_create", "jsn_define_method", "jsn_throw_uninitialized", "jsn_construct" },
    );
}
