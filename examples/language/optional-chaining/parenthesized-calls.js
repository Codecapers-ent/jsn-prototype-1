// A call of a parenthesized optional chain that ends in a member, such as (a?.b)(), keeps the
// member's object as `this`, as a.b() does; when the chain stops at null, the callee is undefined.
const counter = {
  count: 1,
  next() {
    return this === counter ? ++this.count : "lost this";
  },
  inner: {
    value: 10,
    read() {
      return this.value;
    },
  },
};

console.log(counter?.next(), (counter?.next)(), (counter.next)?.(), (counter?.next)?.());
console.log((counter?.["next"])(), (counter?.inner.read)(), (counter.inner?.read)());

const missing = null;
console.log((missing?.next)?.(), missing?.next());
try {
  (missing?.next)();
} catch (error) {
  console.log(error.constructor.name);
}

const tag = { prefix: ">", format(strings, ...values) { return this.prefix + strings.raw.join("|") + values.length; } };
console.log((tag?.format)`a${1}b`);
