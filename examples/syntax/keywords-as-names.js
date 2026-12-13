// Reserved words as property names, after `.`, as keys and as names of methods and imports.
x = a.if + a.class + a.function + a.new + a.typeof + a.default + a.import + a.export
x = a.await + a.yield + a.let + a.static + a.enum + a.null + a.true + a.this + a.super
x = { break: 1, case: 2, catch: 3, continue: 4, debugger: 5, delete: 6, do: 7, else: 8 }
x = { finally: 1, for: 2, in: 3, instanceof: 4, return: 5, switch: 6, throw: 7, try: 8 }
x = { var: 1, void: 2, while: 3, with: 4, implements: 5, interface: 6, package: 7 }
x = { private: 1, protected: 2, public: 3, extends: 4, const: 5 }
a.if()
a?.class
class C { if() {} static class() {} get function() {} set new(v) {} #if = 1; #await }
const exported = 1
export { exported as if }
