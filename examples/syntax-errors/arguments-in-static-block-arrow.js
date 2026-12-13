// A class static block cannot use `arguments`, not even in an arrow function inside it.
class A { static { () => arguments; } }
