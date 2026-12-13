// An arrow function outside any function cannot use `new.target`.
f = () => new.target
