//
// node:internal/typescript-decorators, what a TypeScript class with decorators calls when it
// runs. The TypeScript parser, ts-parse-decorators.zig, turns such a class into code that calls
// these functions, as TypeScript's own output calls tslib's __esDecorate and __runInitializers.
// It decorates the class the way TC39's decorators proposal and TypeScript do: a method, getter
// or setter decorator can replace the function, a field decorator can return an initializer, an
// accessor decorator can replace the getter and the setter and add an initializer, and a class
// decorator can replace the class. Only a module the TypeScript parser wrote the import of can
// import it. docs/typescript-decorators.md explains how it works.
//

// Throws unless `value` is a function or undefined, as a decorator's result must be.
function accept(value) {
  if (value !== undefined && typeof value !== "function") {
    throw new TypeError("Function expected");
  }
  return value;
}

// Gives the function `value` the name `name`, with `prefix` such as "get" before it.
function setFunctionName(value, name, prefix) {
  const fullName = prefix === undefined ? name : `${prefix} ${name}`;
  Object.defineProperty(value, "name", { configurable: true, value: fullName });
  return value;
}

// The metadata object of a class whose base class is `parent`, when Symbol.metadata exists.
function metadataFor(parent) {
  if (typeof Symbol !== "function" || !Symbol.metadata) {
    return undefined;
  }
  const inherited = parent === null || parent === undefined ? null : parent[Symbol.metadata];
  return Object.create(inherited ?? null);
}

// Calls each of `initializers` on `receiver`, passing each the value the one before returned.
function runInitializers(receiver, initializers, value) {
  for (const initializer of initializers) {
    value = initializer.call(receiver, value);
  }
  return value;
}

// Calls each of `extraInitializers` on `receiver`, as context.addInitializer asked.
function runExtraInitializers(receiver, extraInitializers) {
  for (const initializer of extraInitializers) {
    initializer.call(receiver);
  }
}

// What the context's `access` holds for an element that is not private, read by its name.
function publicAccess(kind, name) {
  const access = { has: (object) => name in object };
  if (kind !== "setter") {
    access.get = (object) => object[name];
  }
  if (kind === "setter" || kind === "field" || kind === "accessor") {
    access.set = (object, value) => {
      object[name] = value;
    };
  }
  return access;
}

// What the context's `access` holds for a private element, from the functions the class wrote.
function privateAccess(kind, has, get, set) {
  const access = { has };
  if (kind !== "setter") {
    access.get = get;
  }
  if (kind === "setter" || kind === "field" || kind === "accessor") {
    access.set = set;
  }
  return access;
}

// Applies `decorators`, last first, to the element `context` describes, whose current functions
// are in `descriptor`, as tslib's __esDecorate does. A field's and an accessor's initializers go
// in `initializers`, and context.addInitializer's in `extraInitializers`.
function applyDecorators(descriptor, decorators, contextIn, initializers, extraInitializers) {
  const kind = contextIn.kind;
  const key = kind === "getter" ? "get" : kind === "setter" ? "set" : "value";
  let done = false;
  for (let index = decorators.length - 1; index >= 0; index -= 1) {
    const context = { ...contextIn };
    if (contextIn.access !== undefined) {
      context.access = { ...contextIn.access };
    }
    context.addInitializer = (initializer) => {
      if (done) {
        throw new TypeError("Cannot add initializers after decoration has completed");
      }
      if (typeof initializer !== "function") {
        throw new TypeError("Function expected");
      }
      extraInitializers.push(initializer);
    };
    const value = kind === "accessor" ? { get: descriptor.get, set: descriptor.set } :
      descriptor[key];
    const result = decorators[index](value, context);
    if (kind === "accessor") {
      if (result === undefined) {
        continue;
      }
      if (result === null || typeof result !== "object") {
        throw new TypeError("Object expected");
      }
      const getter = accept(result.get);
      if (getter !== undefined) descriptor.get = getter;
      const setter = accept(result.set);
      if (setter !== undefined) descriptor.set = setter;
      const initializer = accept(result.init);
      if (initializer !== undefined) initializers.unshift(initializer);
    } else {
      const replacement = accept(result);
      if (replacement === undefined) {
        continue;
      }
      if (kind === "field") {
        initializers.unshift(replacement);
      } else {
        descriptor[key] = replacement;
      }
    }
  }
  done = true;
}

// Starts the decoration of one class: `classDecorators` are its class decorators and
// `elementDecorators` holds each decorated element's, in the order of the class's records, all
// evaluated before the class, where the class's declaration stands.
export function prepare(classDecorators, elementDecorators) {
  return {
    classDecorators,
    elementDecorators,
    records: [],
    value: undefined,
    functions: [],
    initializers: elementDecorators.map(() => []),
    extraInitializers: elementDecorators.map(() => []),
    staticExtraInitializers: [],
    instanceExtraInitializers: [],
    classExtraInitializers: [],
    previous: [],
    lastStatic: undefined,
    lastInstance: undefined,
  };
}

// The four passes decorate applies element decorators in, as the proposal and TypeScript do:
// the static methods and accessors, the instance ones, the static fields, the instance fields.
function passOf(record) {
  const isField = record[0] === "field";
  return (isField ? 2 : 0) + (record[2] ? 0 : 1);
}

// Notes which decorated field or accessor comes before each one, of the same staticness, so its
// extra initializers run once that one's value is set, and which comes last.
function notePrevious(state, records) {
  let lastStatic;
  let lastInstance;
  records.forEach((record, index) => {
    if (record[0] !== "field" && record[0] !== "accessor") {
      return;
    }
    if (record[2]) {
      state.previous[index] = lastStatic;
      lastStatic = index;
    } else {
      state.previous[index] = lastInstance;
      lastInstance = index;
    }
  });
  state.lastStatic = lastStatic;
  state.lastInstance = lastInstance;
}

// The descriptor a decorated element starts from: the functions a private element's class wrote
// into its record, or what the class or its prototype holds under the element's name.
function descriptorOf(record, target) {
  const [kind, name, , , , , first, second] = record;
  if (kind === "field") {
    return {};
  }
  if (name.startsWith("#")) {
    if (kind === "method") return { value: setFunctionName(first, name) };
    if (kind === "getter") return { get: setFunctionName(first, name, "get") };
    if (kind === "setter") return { set: setFunctionName(first, name, "set") };
    return {
      get: setFunctionName(first, name, "get"),
      set: setFunctionName(second, name, "set"),
    };
  }
  return Object.getOwnPropertyDescriptor(target, name) ?? {};
}

// Decorates the element of `records` at `index` on `classValue`.
function decorateElement(classValue, state, metadata, index) {
  const record = state.records[index];
  const [kind, name, isStatic, has, get, set] = record;
  const isPrivate = name.startsWith("#");
  const target = isStatic ? classValue : classValue.prototype;
  const descriptor = descriptorOf(record, target);
  const context = {
    kind,
    name,
    static: isStatic,
    private: isPrivate,
    access: isPrivate ? privateAccess(kind, has, get, set) : publicAccess(kind, name),
    metadata,
  };
  let extraInitializers = state.extraInitializers[index];
  if (kind !== "field" && kind !== "accessor") {
    extraInitializers = isStatic ? state.staticExtraInitializers :
      state.instanceExtraInitializers;
  }
  applyDecorators(
    descriptor,
    state.elementDecorators[index],
    context,
    state.initializers[index],
    extraInitializers,
  );
  if (isPrivate) {
    state.functions[index] = descriptor;
  } else if (kind !== "field") {
    Object.defineProperty(target, name, descriptor);
  }
}

// Decorates the class `classValue` from its first static block, before its static fields get
// their values: each element of `records`, one for each decorated element with its kind, name,
// whether it is static and, for a private one, the functions that reach it, then the class.
// Runs the static methods' extra initializers last.
export function decorate(classValue, state, records) {
  state.records = records;
  notePrevious(state, records);
  const metadata = metadataFor(Object.getPrototypeOf(classValue));
  for (let pass = 0; pass < 4; pass += 1) {
    records.forEach((record, index) => {
      if (passOf(record) === pass) {
        decorateElement(classValue, state, metadata, index);
      }
    });
  }
  const descriptor = { value: classValue };
  if (state.classDecorators.length > 0) {
    applyDecorators(
      descriptor,
      state.classDecorators,
      { kind: "class", name: classValue.name, metadata },
      [],
      state.classExtraInitializers,
    );
  }
  state.value = descriptor.value;
  if (metadata !== undefined) {
    Object.defineProperty(state.value, Symbol.metadata, {
      enumerable: true,
      configurable: true,
      writable: true,
      value: metadata,
    });
  }
  runExtraInitializers(state.value, state.staticExtraInitializers);
}

// Gives the decorated field or accessor at `index` its value on `receiver`, from the field's
// own `value` through its decorators' initializers, after the extra initializers of the
// decorated field before it.
export function initialize(receiver, state, index, value) {
  const previous = state.previous[index];
  if (previous !== undefined) {
    runExtraInitializers(receiver, state.extraInitializers[previous]);
  }
  return runInitializers(receiver, state.initializers[index], value);
}

// Runs the instance methods' extra initializers on `receiver`, from a private field the class
// starts with.
export function startInstance(receiver, state) {
  runExtraInitializers(receiver, state.instanceExtraInitializers);
}

// Runs the extra initializers of the last decorated instance field on `receiver`, from a
// private field the class ends with.
export function endInstance(receiver, state) {
  if (state.lastInstance !== undefined) {
    runExtraInitializers(receiver, state.extraInitializers[state.lastInstance]);
  }
}

// Runs the extra initializers of the last decorated static field and the class's, from the
// static block the class ends with.
export function finishClass(classValue, state) {
  if (state.lastStatic !== undefined) {
    runExtraInitializers(classValue, state.extraInitializers[state.lastStatic]);
  }
  runExtraInitializers(state.value, state.classExtraInitializers);
}

// The function a decorated private method's getter returns.
export function privateMethod(state, index) {
  return state.functions[index].value;
}

// Calls the getter a decorated private getter or accessor's getter has after decorating.
export function privateGet(state, index, receiver) {
  return state.functions[index].get.call(receiver);
}

// Calls the setter a decorated private setter or accessor's setter has after decorating.
export function privateSet(state, index, receiver, value) {
  state.functions[index].set.call(receiver, value);
}
