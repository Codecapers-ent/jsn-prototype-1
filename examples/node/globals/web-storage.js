// Storage and sessionStorage: items as properties and through the methods, keys in their
// order, values turned to strings, the errors node's C++ throws, and localStorage, which
// node gives only with --localstorage-file.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

console.log(typeof Storage, Storage.length, Object.getOwnPropertyNames(Storage.prototype));
attempt(() => new Storage());
console.log(sessionStorage instanceof Storage, sessionStorage.length);
sessionStorage.setItem("b", 2);
sessionStorage.a = { toString: () => "one" };
sessionStorage["c"] = null;
console.log(sessionStorage.length, sessionStorage.getItem("a"), sessionStorage.b, sessionStorage.c);
console.log(Object.keys(sessionStorage), JSON.stringify(sessionStorage));
console.log(sessionStorage.key(0), sessionStorage.key(5), "a" in sessionStorage, "z" in sessionStorage);
console.log(sessionStorage.getItem("missing"), sessionStorage.missing);
delete sessionStorage.a;
sessionStorage.removeItem("b");
console.log(sessionStorage.length, Object.keys(sessionStorage));
attempt(() => sessionStorage.getItem());
attempt(() => sessionStorage.setItem("x"));
attempt(() => Storage.prototype.getItem.call({}, "x"));
sessionStorage.clear();
console.log(sessionStorage.length);
