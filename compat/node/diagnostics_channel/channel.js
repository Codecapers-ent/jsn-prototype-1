// Behaviour: diagnostics_channel channel
//
// Subscribes, publishes and unsubscribes on a named channel.
//

import { channel, hasSubscribers, subscribe, unsubscribe } from "node:diagnostics_channel"

const events = channel("compat:event")
console.log(events.name, events.hasSubscribers, hasSubscribers("compat:event"))
const handler = (message, name) => console.log(message, name)
subscribe("compat:event", handler)
events.publish(1)
console.log(unsubscribe("compat:event", handler), events.hasSubscribers)
