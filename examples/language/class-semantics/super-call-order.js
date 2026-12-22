// super() binds `this` before it runs the class's field initializers, so a second super() throws
// its ReferenceError without running them again, and a field initializer that reads `this` of an
// arrow made in the constructor before super() sees the object.
let runs = 0;

class Base {}

class Twice extends Base {
  field = ++runs;
  constructor() {
    super();
    try {
      super();
    } catch (error) {
      console.log(error.constructor.name, error.message);
    }
  }
}

const twice = new Twice();
console.log(runs, twice.field);

class Failing extends Base {
  field = (() => {
    throw new Error("field initializer");
  })();
  constructor() {
    try {
      super();
    } catch (error) {
      console.log("caught", error.message, typeof this);
    }
  }
}
new Failing();

class Reader extends Base {
  constructor() {
    const read = () => this;
    let seen;
    class Inner extends Base {
      value = (seen = typeof read);
    }
    super();
    new Inner();
    console.log(seen, read() === this);
  }
}
new Reader();

let order = [];
class Named extends Base {
  first = order.push("first");
  second = order.push("second");
  constructor(...items) {
    order.push("before super");
    super(...items);
    order.push("after super");
  }
}
new Named(1, 2);
console.log(order.join(", "));
