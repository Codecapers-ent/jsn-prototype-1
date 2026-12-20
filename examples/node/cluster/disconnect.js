// A worker that disconnects itself: the primary sees exitedAfterDisconnect, then the worker
// exits on its own once nothing keeps it alive. The worker's exit code comes through.
import cluster from "node:cluster";

if (cluster.isPrimary) {
  cluster.setupPrimary({ silent: false });
  console.log("settings", cluster.settings.silent);
  const worker = cluster.fork();
  worker.on("disconnect", () => console.log("worker disconnect", worker.exitedAfterDisconnect));
  worker.on("exit", (code, signal) => console.log("worker exit", code, signal, worker.state));
} else {
  process.exitCode = 4;
  cluster.worker.disconnect();
}
