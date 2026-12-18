import { boundedChannel, tracingChannel } from "node:diagnostics_channel";

const bounded = boundedChannel("app:bounded");
bounded.subscribe({
    start: (context) => console.log("bounded start", context.id),
    end: (context) => console.log("bounded end", context.id, context.result),
});
console.log(bounded.run({ id: 1 }, () => "done"));

const tracing = tracingChannel("app:trace");
tracing.subscribe({
    start: (context) => console.log("start", context.id),
    end: (context) => console.log("end", context.id, context.result),
    asyncStart: (context) => console.log("asyncStart", context.id),
    asyncEnd: (context) => console.log("asyncEnd", context.id, context.result),
    error: (context) => console.log("error", context.id, context.error.message),
});
console.log(tracing.traceSync(() => 7, { id: 2 }));
try {
    tracing.traceSync(() => {
        throw new Error("boom");
    }, { id: 3 });
} catch (error) {
    console.log("caught", error.message);
}
console.log(await tracing.tracePromise(async () => 8, { id: 4 }));
console.log(tracing.traceCallback((callback) => {
    callback(null, 9);
    return 10;
}, -1, { id: 5 }, null, (error, result) => console.log("callback", error, result)));
