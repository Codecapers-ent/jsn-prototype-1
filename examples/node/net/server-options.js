import net from "node:net";

const blockList = new net.BlockList();
blockList.addAddress("192.0.2.1");
const server = net.createServer({ blockList, keepAlive: true, noDelay: true }, (socket) => {
  console.log("connection", socket.remoteAddress, socket.remoteFamily);
  server.getConnections((error, count) => console.log("connections", error, count));
  socket.end("welcome");
});
console.log("options", server.allowHalfOpen, server.pauseOnConnect, server.noDelay);
console.log("keepAlive", server.keepAlive, server.keepAliveInitialDelay, server.highWaterMark);
server.maxConnections = 4;
console.log("maxConnections", server.maxConnections, server.listening, server.address());
server.listen({ port: 0, host: "127.0.0.1", backlog: 16 }, () => {
  console.log("listening", server.listening, server.address().family);
  const socket = net.createConnection(server.address().port, "127.0.0.1");
  let received = "";
  socket.on("data", (chunk) => {
    received += chunk;
  });
  socket.on("close", () => {
    console.log("received", received);
    server.close(() => console.log("closed", server.listening));
  });
});
