// A plain function inside a method cannot use `super`.
x = { m() { return function () { super.x } } }
