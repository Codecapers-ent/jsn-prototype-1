import { channel, hasSubscribers, subscribe, unsubscribe } from "node:diagnostics_channel";

const events = channel("app:event");
console.log(events.name, events.hasSubscribers, hasSubscribers("app:event"));
const handler = (message, name) => console.log("got", message, name);
subscribe("app:event", handler);
console.log(events.hasSubscribers, hasSubscribers("app:event"));
events.publish(42);
console.log(unsubscribe("app:event", handler), events.hasSubscribers);
events.publish(43);
console.log(channel("app:event") === events);
try {
    channel(1);
} catch (error) {
    console.log(error.code, error.message);
}
