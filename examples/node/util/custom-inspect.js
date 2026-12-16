// util.inspect calls a custom inspect method with the depth left, its options with the caller's
// own keys, and util.inspect itself, and leaves it alone with customInspect: false.
import util from "node:util";

class Temperature {
  constructor(celsius) {
    this.celsius = celsius;
  }
  [util.inspect.custom](depth, options, inspect) {
    const keys = Object.keys(options).join(",");
    return `${inspect(this.celsius, options)}°C depth=${depth} unit=${options.unit} same=${inspect === util.inspect} keys=${keys}`;
  }
}
console.log(util.inspect(new Temperature(21), { unit: "C" }));
console.log(util.inspect({ room: { now: new Temperature(19) } }, { depth: null }));
console.log(util.inspect({ room: { now: new Temperature(19) } }, { depth: 0 }));
console.log(util.inspect(new Temperature(30), { customInspect: false }));
console.log(util.inspect(new Proxy(new Temperature(5), {})));
