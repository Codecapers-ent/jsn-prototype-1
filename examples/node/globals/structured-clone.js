// structuredClone: cycles and shared references, arrays with holes and extra properties, dates,
// regular expressions, maps and sets, buffers and views that share a buffer, wrapped primitives,
// errors with their name, message, stack and cause, objects made by classes, a transferred
// buffer, and the DataCloneError for values it cannot copy.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message, error.constructor.name);
  }
}

// The message of a function's DataCloneError holds its source text, which jsn does not keep, as
// docs/scope.md says, so these print only the error's name and code.
function attemptFunction(run) {
  try {
    run();
  } catch (error) {
    console.log(error.name, error.code, error instanceof DOMException);
  }
}

attempt(() => structuredClone());
attemptFunction(() => structuredClone(() => {}));
attemptFunction(() => structuredClone({ fn() {} }));
attempt(() => structuredClone(Symbol("s")));
attempt(() => structuredClone(new WeakMap()));
attempt(() => structuredClone(Promise.resolve()));

class Point {
  constructor() {
    this.a = 1;
  }

  get b() {
    return 2;
  }
}
attempt(() => structuredClone(new Point()));
attempt(() => structuredClone([1, , 3]));
attempt(() => {
  const list = [1, 2];
  list.x = 5;
  return structuredClone(list);
});
attempt(() => {
  const error = new RangeError("m", { cause: { deep: 1 } });
  const copy = structuredClone(error);
  return [copy.name, copy.constructor.name, copy.message, copy.cause, copy.stack === error.stack, copy !== error];
});
attempt(() => {
  const error = new TypeError("x");
  error.extra = 1;
  error.name = "Custom";
  const copy = structuredClone(error);
  return [copy.name, copy.constructor.name, copy.extra, copy.message];
});
attempt(() => structuredClone(/a/gi));
attempt(() => structuredClone(new Date(5)));
attempt(() => structuredClone(new Map([[{ a: 1 }, new Set([1])]])));
attempt(() => {
  const buffer = new ArrayBuffer(8);
  const view = new Uint8Array(buffer, 2, 3);
  const data = new DataView(buffer);
  const copy = structuredClone({ view, data });
  return [copy.view.buffer === copy.data.buffer, copy.view.byteOffset, copy.view.length, copy.view.buffer !== buffer];
});
attempt(() => structuredClone(Object(1n)));
attempt(() => structuredClone(Object("s")));
attempt(() => structuredClone(Object(false)));
attempt(() => structuredClone(-0));
attempt(() => structuredClone({ [Symbol("k")]: 1, a: undefined }));
attempt(() => structuredClone(Object.create(null, { x: { value: 1, enumerable: true } })));
attempt(() => structuredClone(new (class Sub extends Map {})([[1, 2]])));
attempt(() => structuredClone({ a: 1 }, { transfer: [] }));
attempt(() => {
  const buffer = new ArrayBuffer(4);
  const copy = structuredClone(buffer, { transfer: [buffer] });
  return [buffer.byteLength, copy.byteLength];
});
attempt(() => {
  const shared = { n: 1 };
  const original = { left: shared, right: shared };
  original.self = original;
  const copy = structuredClone(original);
  return [copy.left === copy.right, copy.self === copy, copy.left !== shared];
});
