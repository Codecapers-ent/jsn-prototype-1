// MessageChannel and MessagePort: the classes and their errors, messages copied with the
// structured clone algorithm and delivered in order, after the ticks and microtasks of the
// code that posted them and before setImmediate, ticks and microtasks between messages,
// node-style and web listeners, onmessage, start and the reference counting that keeps the
// loop alive, and close, which closes both ports after the queued messages.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

console.log(typeof MessageChannel, MessageChannel.length, MessagePort.length);
console.log(Object.getPrototypeOf(MessagePort).name, Object.getPrototypeOf(MessagePort).defaultMaxListeners);
console.log(Object.getOwnPropertyNames(MessagePort.prototype));
console.log(Object.prototype.toString.call(new MessageChannel()));
attempt(() => new MessagePort());
attempt(() => MessageChannel());

const { port1, port2 } = new MessageChannel();
console.log(port1 instanceof MessagePort, port1 instanceof EventTarget, Object.prototype.toString.call(port1));
console.log(port1.hasRef(), port1.eventNames(), port1.listenerCount("message"), port1.getMaxListeners());
attempt(() => port1.postMessage());
attempt(() => port1.postMessage(Symbol("no")));
attempt(() => port1.postMessage(1, 5));

const original = { list: [1, 2, 3], when: new Date(0), map: new Map([["a", 1]]) };
port2.on("message", (value) => {
  console.log("port2 got", JSON.stringify(value), value === original, value instanceof Object);
  if (value === "last") {
    port2.close(() => console.log("port2 close callback"));
  }
});
console.log(port2.hasRef(), port2.listenerCount("message"));
console.log(port1.postMessage(original), port1.postMessage("tick"), port1.postMessage("last"));
process.nextTick(() => console.log("tick after posting"));
Promise.resolve().then(() => console.log("microtask after posting"));
setImmediate(() => console.log("immediate after posting"));
// port1's close event comes a moment after port2's close callback, in node as in jsn, so
// where it falls among the timers below depends on the platform's timing: it is printed
// when the process exits instead.
let port1Closed = "port1 not closed";
port1.addEventListener("close", (event) => {
  port1Closed = `port1 close ${event.type} ${event.constructor.name}`;
});
process.on("exit", () => console.log(port1Closed));

const second = new MessageChannel();
second.port2.onmessage = (event) => {
  console.log("onmessage", event.constructor.name, event.type, event.data, event.ports.length, event.target === second.port2);
  process.nextTick(() => console.log("tick inside", event.data));
  Promise.resolve().then(() => console.log("microtask inside", event.data));
  if (event.data === 2) {
    second.port2.onmessage = null;
    console.log("handler off", second.port2.hasRef(), second.port2.listenerCount("message"));
    second.port1.postMessage(3);
    setTimeout(() => {
      console.log("third not delivered yet");
      second.port2.start();
      second.port2.addEventListener("message", (later) => {
        console.log("listener got", later.data);
        second.port1.close();
      }, { once: true });
    }, 5);
  }
};
console.log(second.port2.hasRef(), typeof second.port2.onmessage);
second.port1.postMessage(1);
second.port1.postMessage(2);
second.port2.addEventListener("close", () => console.log("second port2 closed"));

const quiet = new MessageChannel();
quiet.port1.postMessage("never read");
console.log("quiet", quiet.port1.hasRef(), quiet.port2.hasRef());
