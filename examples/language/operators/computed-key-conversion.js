//
// When a computed key is an object, node converts it with its toString each time a property
// is read or written: once for o[k] or o[k] = v, and twice for o[k] += 1, o[k]++ and a logical
// assignment that writes, once for the read and once for the write. The base is checked before
// the key, so null[k] += 1 throws without calling toString.
//

const calls = [];
const key = {
  toString() {
    calls.push("toString");
    return "count";
  },
};
const target = { count: 1 };

function measure(label, operation) {
  calls.length = 0;
  operation();
  console.log(`${label}: ${calls.length} conversions, count is ${target.count}`);
}

measure("read", () => target[key]);
measure("write", () => {
  target[key] = 2;
});
measure("+=", () => {
  target[key] += 3;
});
measure("++", () => {
  target[key]++;
});
measure("--", () => {
  --target[key];
});
measure("**=", () => {
  target[key] **= 1;
});
measure("&&= that writes", () => {
  target[key] &&= 7;
});
measure("||= that does not write", () => {
  target[key] ||= 8;
});
measure("??= that does not write", () => {
  target[key] ??= 9;
});

class Base {}
class Derived extends Base {
  bump() {
    super[key] = 1;
    super[key] += 1;
    return this.count;
  }
}
calls.length = 0;
console.log("super:", new Derived().bump(), calls.length, "conversions");

for (const base of [null, undefined]) {
  calls.length = 0;
  try {
    base[key] += 1;
  } catch (error) {
    console.log(error.constructor.name, error.message, calls.length, "conversions");
  }
}
