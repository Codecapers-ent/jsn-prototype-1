// BroadcastChannel: channels of one name get each other's messages, never their own or
// another name's, as MessageEvents; the name getter, close, ref and unref, and the errors
// for wrong arguments and a closed channel.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

console.log(typeof BroadcastChannel, BroadcastChannel.length);
console.log(Object.getOwnPropertyNames(BroadcastChannel.prototype));
attempt(() => new BroadcastChannel());
attempt(() => BroadcastChannel.prototype.name);

const first = new BroadcastChannel("news");
const second = new BroadcastChannel("news");
const third = new BroadcastChannel("news");
const other = new BroadcastChannel("sports");
console.log(first.name, other.name, Object.prototype.toString.call(first), first instanceof EventTarget);
attempt(() => first.postMessage());
attempt(() => first.postMessage(Symbol("no")));

let received = 0;
function listen(channel, label) {
  channel.onmessage = (event) => {
    console.log(label, "got", JSON.stringify(event.data), event.constructor.name, event.target === channel);
    received += 1;
    if (received === 4) {
      first.close();
      second.close();
      third.close();
      other.close();
      attempt(() => first.postMessage("late"));
      console.log("closed", first.name);
    }
  };
}
listen(first, "first");
listen(second, "second");
listen(third, "third");
listen(other, "other");
first.postMessage({ headline: "one" });
second.postMessage("two");
console.log(first.ref() === first, first.unref() === first);
first.ref();
