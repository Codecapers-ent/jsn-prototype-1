// A class static block cannot use `await`.
class C { static { await 1 } }
