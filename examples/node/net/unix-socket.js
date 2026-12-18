import net from "node:net";
import os from "node:os";
import path from "node:path";

let socketPath = path.join(os.tmpdir(), "jsn-net-example-" + process.pid + ".sock");
if (process.platform === "win32") {
  socketPath = "\\\\.\\pipe\\jsn-net-example-" + process.pid;
}
const server = net.createServer((socket) => {
  socket.on("data", (chunk) => socket.end("unix " + chunk));
});
server.listen(socketPath, () => {
  console.log("listening", server.address() === socketPath);
  const socket = net.connect(socketPath, () => socket.end("hello"));
  let received = "";
  socket.on("data", (chunk) => {
    received += chunk;
  });
  socket.on("close", (hadError) => {
    console.log("received", received, hadError);
    server.close(() => console.log("closed"));
  });
});
