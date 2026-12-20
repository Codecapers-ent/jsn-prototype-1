// The primary forks a worker of this same program: setup, fork, online, a message each way,
// the worker's id, the primary disconnecting it, and its exit. The worker prints nothing,
// so the output does not depend on how the two processes' writes interleave.
import cluster from "node:cluster";

if (cluster.isPrimary) {
  console.log("primary", cluster.isPrimary, cluster.isWorker, typeof cluster.fork, cluster.worker);
  console.log("policies", cluster.SCHED_NONE, cluster.SCHED_RR, cluster.schedulingPolicy === cluster.SCHED_RR || cluster.schedulingPolicy === cluster.SCHED_NONE);
  cluster.on("setup", (settings) => console.log("setup", settings.silent, Array.isArray(settings.args), Array.isArray(settings.execArgv)));
  cluster.on("fork", (worker) => console.log("fork", worker.id, worker.state));
  cluster.on("online", (worker) => {
    console.log("online", worker.id, worker.state);
    worker.send({ hello: worker.id });
  });
  cluster.on("message", (worker, message) => {
    console.log("message", worker.id, JSON.stringify(message));
    worker.disconnect();
    console.log("after disconnect", worker.exitedAfterDisconnect, Object.keys(cluster.workers));
  });
  cluster.on("disconnect", (worker) => console.log("disconnect", worker.id, worker.state));
  cluster.on("exit", (worker, code, signal) => {
    console.log("exit", worker.id, code, signal, worker.isDead(), worker.state, worker.exitedAfterDisconnect);
  });
  const worker = cluster.fork({ EXAMPLE_VALUE: "from the primary" });
  console.log("forked", worker.id, worker.isConnected(), worker.isDead(), worker instanceof cluster.Worker);
  console.log("workers", Object.keys(cluster.workers));
} else {
  process.on("message", (message) => {
    process.send({
      got: message,
      id: cluster.worker.id,
      state: cluster.worker.state,
      isWorker: cluster.isWorker,
      value: process.env.EXAMPLE_VALUE,
      uniqueId: process.env.NODE_UNIQUE_ID,
    });
  });
}
