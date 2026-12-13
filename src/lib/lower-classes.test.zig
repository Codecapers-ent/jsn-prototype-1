//
// Tests lower-classes.zig: class definitions with private names, fields, accessors, static
// methods and a heritage, lowered as whole programs.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const check_allocation_failures = fixture_module.check_allocation_failures;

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

test "static blocks, static and computed fields, private methods and accessors" {
    const source = "let k = \"f\";\nclass C {\n  static s = 1; static #p = 2; [k] = 3; f2 = () " ++
        "=> 4; #q;\n" ++
        "  static { C.t = C.#p; }\n  #m() { return this.#q; } get #a() { return 1; } set #a(v) " ++
        "{}\n" ++
        "  static #sm() { return 5; } static get #sa() { return 6; } static set #sa(v) {}\n" ++
        "  set x(v) {} get [k]() { return 1; } set [k](v) {} static [k]() {} async *g() {}\n" ++
        "  run() { this.#a = this.#m(); return C.#sm() + C.#sa; }\n}\n" ++
        "let E = class Named extends C { constructor(...a) { super(...a); } static h = Named; " ++
        "};\n" ++
        "console.log(new C().run(), new E(), C.s);\n";
    try expect_calls_in_order(source, &.{ "jsn_class_create", "jsn_define_method" });
    try check_allocation_failures(source);
}

test "fields with anonymous functions and a class in a nested block" {
    const source = "{ class B { a = function () {}; static b = class {}; ['c'] = 1; 'd' = 2; 5 " ++
        "= 3; } new B(); }\n";
    try check_allocation_failures(source);
}

test "a class under a computed key is named at run time; static blocks beside private methods" {
    const source = "let k = \"n\";\nlet o = { [k]: class {} };\n" ++
        "class S { static {} #m() {} static #n() {} static { S.v = 1; } x = 1; " ++
        "}\nconsole.log(o, new S());\n";
    try expect_calls_in_order(source, &.{"jsn_function_set_name"});
    try check_allocation_failures(source);
}
