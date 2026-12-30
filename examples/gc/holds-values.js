// Every kind of value that holds other values keeps them through collections. Each holder is
// given a value that nothing else keeps, then the program allocates far more than the heap's
// collection threshold, so the collector runs many times, and the values are read back. Run with
// the stress version of jsn (-Dgc-stress), which collects at every allocation and spoils freed
// cells, a value its holder fails to keep shows as wrong output or a crash.
import { EventEmitter } from "node:events";
import { Readable } from "node:stream";
import moduleDefault, * as moduleNamespace from "./holder-module.js";

const fresh = (label) => ({ label, list: [label, { deeper: `${label}!` }] });
const show = (label, value) => console.log(label, JSON.stringify(value));

function churn() {
  let keep = 0;
  for (let round = 0; round < 40; round += 1) {
    const garbage = [];
    for (let i = 0; i < 4000; i += 1) garbage.push({ i, text: `garbage ${round} ${i}`, list: [i] });
    keep += garbage.length;
  }
  return keep;
}

// Objects, arrays and closures.
const object = { a: fresh("object") };
const dictionary = {};
for (let i = 0; i < 200; i += 1) dictionary[`key${i}`] = fresh(`dictionary ${i}`);
delete dictionary.key5;
const holey = [];
holey[1000] = fresh("holey");
const sparse = [];
sparse[2 ** 31] = fresh("sparse");
const closure = ((captured) => () => captured)(fresh("closure"));
const counter = (() => { let count = fresh("let in a closure"); return () => count; })();
const bound = function (a, b) { return [this.label, a.label, b.label]; }.bind(fresh("bound this"), fresh("bound a"));
const accessor = { get value() { return this._hidden; }, _hidden: fresh("getter") };
const args = (function () { return arguments; })(fresh("arguments"), 2);
const frozen = Object.freeze({ inner: fresh("frozen") });
const symbolKey = Symbol(`symbol ${"description"}`);
const symbolHolder = { [symbolKey]: fresh("symbol key") };

// Classes and private state.
class Box {
  #value;
  static #shared = fresh("static private");
  constructor(value) { this.#value = value; }
  get value() { return this.#value; }
  static get shared() { return Box.#shared; }
}
const box = new Box(fresh("private field"));

// Collections and weak collections.
const map = new Map([[fresh("map key"), fresh("map value")]]);
const set = new Set([fresh("set")]);
const weakKey = { name: "weak key" };
const weakMap = new WeakMap([[weakKey, fresh("weak map value")]]);
const weakSet = new WeakSet([weakKey]);
const weakRef = new WeakRef(weakKey);
const registry = new FinalizationRegistry(() => {});
registry.register(weakKey, fresh("held value"));

// Iterators and generators part way through.
const arrayIterator = [fresh("array iterator 0"), fresh("array iterator 1")].values();
arrayIterator.next();
const mapIterator = new Map([[1, fresh("map iterator")]]).entries();
const stringIterator = `${"str"}${"ing"}`[Symbol.iterator]();
stringIterator.next();
function* generator(start) {
  const local = fresh("generator local");
  yield start;
  yield local;
}
const suspended = generator(fresh("generator argument"));
suspended.next();
const helper = [fresh("helper 0"), fresh("helper 1")].values().map((value) => value.label).filter(Boolean);
const regexp = /(?<word>\w+)/g;
const regexpIterator = `${"matched "}${"words"}`.matchAll(regexp);
regexpIterator.next();

// Promises, async functions and async generators waiting.
const resolved = Promise.resolve(fresh("resolved"));
let release;
const gate = new Promise((resolve) => { release = resolve; });
async function waiting(value) {
  const local = fresh("async local");
  const result = await gate;
  return [value.label, local.label, result.label];
}
const pending = waiting(fresh("async argument"));
async function* asyncGenerator() {
  const local = fresh("async generator local");
  await null;
  yield local;
}
const asyncIterator = asyncGenerator();
const asyncStep = asyncIterator.next();
const reaction = gate.then((value) => [value.label, "then"]);

// Errors, strings, numbers and other built-ins.
const error = new Error("with a cause", { cause: fresh("cause") });
const aggregate = new AggregateError([fresh("aggregate")], "many");
let rope = "";
for (let i = 0; i < 50; i += 1) rope += `${i},`;
const big = 2n ** 200n + BigInt(rope.length);
const date = new Date(0);
const proxy = new Proxy(fresh("proxy target"), { get: (target, key) => (key === "label" ? `${target.label} through a handler` : target[key]) });
const buffer = new ArrayBuffer(16);
new Uint8Array(buffer).fill(7);
const view = new DataView(buffer, 4);
const typed = new Float64Array([1.5, 2.5]);
const nodeBuffer = Buffer.from("buffer text");
const emitter = new EventEmitter();
const listened = fresh("listener");
emitter.on("event", () => listened);
const target = new EventTarget();
let heard = null;
const event = fresh("event target");
target.addEventListener("ping", () => { heard = event; });
const controller = new AbortController();
const reason = fresh("abort reason");
const stack = new DisposableStack();
const disposed = [];
stack.defer(() => disposed.push(fresh("deferred").label));
const url = new URL(`https://example.com/${"path"}?q=${"value"}`);
const params = new URLSearchParams([["k", `v${1}`]]);
const cloned = structuredClone({ nested: fresh("cloned"), map: new Map([[1, fresh("cloned map")]]) });
const json = JSON.parse(JSON.stringify({ a: fresh("json") }), (key, value) => value);
const tag = (strings) => strings;
const template = tag`a${1}b`;
const timer = new Promise((resolve) => setTimeout((value) => resolve(value), 1, fresh("timer argument")));
const immediate = new Promise((resolve) => setImmediate((value) => resolve(value), fresh("immediate argument")));
const microtask = new Promise((resolve) => queueMicrotask(() => resolve(fresh("microtask"))));
// Wrapper objects, registered symbols and other places a value is kept by the language.
const wrappers = [new String(`wrapped ${"string"}`), new Number(1.5), new Boolean(true), Object(Symbol("wrapped symbol")), Object(10n ** 30n)];
const registered = Symbol.for(`registered ${"symbol"}`);
const revocable = Proxy.revocable(fresh("revocable target"), {});
class Static {
  static held;
  static { Static.held = fresh("static block"); }
}
const perIteration = [];
for (let i = 0; i < 3; i += 1) perIteration.push(() => [i, fresh(`loop ${i}`).label]);
const perIterationValues = [];
for (let i = 0; i < 3; i += 1) { const value = fresh(`loop binding ${i}`); perIterationValues.push(() => value); }
function* delegating() { yield* [fresh("delegated 0"), fresh("delegated 1")]; }
const delegated = delegating();
delegated.next();
const withResolvers = Promise.withResolvers();
const all = Promise.all([gate, fresh("all value")]);
const allSettled = Promise.allSettled([gate, Promise.reject(fresh("all settled reason"))]);
const any = Promise.any([gate, Promise.reject(fresh("any reason"))]);
const race = Promise.race([gate, new Promise(() => {})]);
const forAwait = (async () => { const seen = []; for await (const value of [gate, fresh("for await value")]) seen.push(value.label); return seen; })();
const nextTick = new Promise((resolve) => process.nextTick((value) => resolve(value), fresh("next tick argument")));
const stream = new Readable({ objectMode: true, read() {} });
stream.push(fresh("stream chunk 0"));
stream.push(fresh("stream chunk 1"));
stream.push(null);
const asyncStack = new AsyncDisposableStack();
const asyncDisposed = [];
asyncStack.defer(async () => { asyncDisposed.push(fresh("async disposed").label); });
const channel = new MessageChannel();
const message = new Promise((resolve) => { channel.port2.onmessage = (event) => { channel.port2.close(); resolve(event.data); }; });
channel.port1.postMessage({ sent: fresh("message").label });
moduleNamespace.change();
globalThis.gcGlobal = fresh("global property");

console.log("allocated", churn());

show("object", object.a);
show("dictionary", [dictionary.key0.label, dictionary.key199.list[1], Object.keys(dictionary).length]);
show("holey", holey[1000]);
show("sparse", sparse[2 ** 31]);
show("closure", [closure(), counter()]);
show("bound", bound(fresh("bound b")));
show("getter", accessor.value);
show("arguments", args[0]);
show("frozen", frozen.inner);
show("symbol key", [symbolKey.description, symbolHolder[symbolKey]]);
show("private", [box.value, Box.shared]);
show("map", [...map].map(([key, value]) => [key.label, value.label]));
show("set", [...set]);
show("weak", [weakMap.get(weakKey), weakSet.has(weakKey), weakRef.deref() === weakKey]);
show("array iterator", arrayIterator.next().value);
show("map iterator", mapIterator.next().value);
show("string iterator", [...stringIterator].join(""));
show("generator", [suspended.next().value, suspended.next().value]);
show("helper", [...helper]);
show("regexp iterator", [...regexpIterator].map((match) => match.groups.word));
show("rope", [rope.length, rope.slice(0, 12)]);
show("bigint", big.toString(36));
show("error", [error.cause, aggregate.errors]);
show("date", date.toISOString());
show("proxy", proxy.label);
show("buffers", [[...new Uint8Array(buffer)], view.getUint8(0), [...typed], nodeBuffer.toString()]);
show("emitter", emitter.listeners("event")[0]());
target.dispatchEvent(new Event("ping"));
show("event target", heard);
controller.abort(reason);
show("abort", controller.signal.reason);
stack.dispose();
show("disposed", disposed);
show("url", [url.href, params.toString()]);
show("cloned", [cloned.nested, cloned.map.get(1)]);
show("json", json.a);
show("template", [template === tag`a${1}b`, [...template.raw]]);
show("wrappers", [wrappers[0].valueOf(), wrappers[1].valueOf(), wrappers[2].valueOf(), wrappers[3].description, wrappers[4].toString()]);
show("registered symbol", [registered === Symbol.for("registered symbol"), Symbol.keyFor(registered)]);
show("revocable", revocable.proxy.label);
revocable.revoke();
show("static block", Static.held);
show("per iteration", [perIteration.map((get) => get()), perIterationValues.map((get) => get().label)]);
show("delegated", delegated.next().value);
show("module", [moduleNamespace.exported, moduleNamespace.changed, moduleNamespace.readHidden(), moduleDefault]);
show("global", globalThis.gcGlobal);
show("resolved", await resolved);
release(fresh("released"));
withResolvers.resolve(fresh("with resolvers"));
show("with resolvers", await withResolvers.promise);
show("combinators", [(await all)[1], (await allSettled)[1].reason, (await any).label, (await race).label]);
show("for await", await forAwait);
show("next tick", await nextTick);
show("stream", [stream.read(), stream.read()]);
await asyncStack.disposeAsync();
show("async disposed", asyncDisposed);
show("message", await message);

show("async", await pending);
show("reaction", await reaction);
show("async generator", (await asyncStep).value);
show("timers", [await timer, await immediate, await microtask]);
