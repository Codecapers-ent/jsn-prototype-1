import { channel } from "node:diagnostics_channel";

let current;
const store = {
    withScope(context) {
        const previous = current;
        current = context;
        return {
            [Symbol.dispose]() {
                current = previous;
            },
        };
    },
};
const events = channel("app:store");
events.bindStore(store, (data) => data.value);
console.log(events.hasSubscribers);
console.log(events.runStores({ value: 7 }, () => current), current);
const scope = events.withStoreScope({ value: 8 });
console.log(current);
scope[Symbol.dispose]();
console.log(current, events.unbindStore(store), events.hasSubscribers);
