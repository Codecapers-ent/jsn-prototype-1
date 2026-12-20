// Two workers: one the primary kills with a signal, one that destroys itself from inside,
// and cluster.disconnect calling back once none is left.
import cluster from "node:cluster";

if (cluster.isPrimary) {
  const results = [];
  cluster.on("exit", (worker, code, signal) => {
    results.push([worker.id, code, signal, worker.exitedAfterDisconnect]);
    if (results.length === 2) {
      results.sort((a, b) => a[0] - b[0]);
      for (const result of results) console.log("exit", ...result);
      cluster.disconnect(() => console.log("disconnect callback", Object.keys(cluster.workers)));
    }
  });
  const first = cluster.fork({ EXAMPLE_ROLE: "wait" });
  first.on("online", () => first.kill());
  cluster.fork({ EXAMPLE_ROLE: "destroy" });
} else if (process.env.EXAMPLE_ROLE === "destroy") {
  cluster.worker.destroy();
} else {
  setInterval(() => {}, 1000);
}
