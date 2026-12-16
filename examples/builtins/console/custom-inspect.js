// console.log calls an object's Symbol.for("nodejs.util.inspect.custom") method, also for a
// nested value, and shows a proxy as its target inside Proxy(...), without running its traps.
const custom = Symbol.for("nodejs.util.inspect.custom");

class Money {
  constructor(cents) {
    this.cents = cents;
  }
  [custom](depth, options, inspect) {
    return `Money(${inspect(this.cents / 100, options)}) at depth ${depth}`;
  }
}
console.log(new Money(250));
console.log({ wallet: { cash: new Money(1000), cards: [new Money(5)] } });
console.log("%s and %O", new Money(1), new Money(2));

class Lines {
  [custom]() {
    return "first line\nsecond line";
  }
}
console.log({ nested: { text: new Lines() } });

class Replaced {
  [custom]() {
    return { shownInstead: true };
  }
}
class Itself {
  constructor() {
    this.kept = 1;
  }
  [custom]() {
    return this;
  }
}
console.log([new Replaced(), new Itself()], Money.prototype);

const watched = new Proxy({ a: 1 }, {
  get(target, key) {
    console.log("the get trap ran for", String(key));
    return target[key];
  },
});
console.log(watched, [new Proxy([1, 2], {})], new Proxy(new Proxy({}, {}), {}));
const { proxy, revoke } = Proxy.revocable({}, {});
revoke();
console.log(proxy, { inside: proxy });

try {
  throw new (class Problem extends Error {
    [custom]() {
      return "a custom error";
    }
  })("boom");
} catch (error) {
  console.log(error);
}
