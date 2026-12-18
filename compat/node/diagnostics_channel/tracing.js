// Behaviour: diagnostics_channel tracingChannel
//
// Traces a synchronous call and a promise, publishing start, end and async events.
//

import { tracingChannel } from "node:diagnostics_channel"

const tracing = tracingChannel("compat:trace")
tracing.subscribe({
    start: (context) => console.log("start", context.id),
    end: (context) => console.log("end", context.id, context.result),
    asyncStart: (context) => console.log("asyncStart", context.id),
    asyncEnd: (context) => console.log("asyncEnd", context.id, context.result),
})
console.log(tracing.traceSync(() => 7, { id: 1 }))
console.log(await tracing.tracePromise(async () => 8, { id: 2 }))
