import net from "node:net";

const server = net.createServer((socket) => {
  socket.on("data", (chunk) => socket.end(chunk));
});
server.listen(0, "127.0.0.1", () => {
  const socket = new net.Socket();
  console.log("before", socket.pending, socket.connecting, socket.destroyed, socket.readyState);
  console.log("ref", socket.ref() === socket, socket.unref() === socket, socket.ref() === socket);
  socket.connect(server.address().port, "127.0.0.1", () => {
    console.log("connected", socket.pending, socket.readyState, socket.localAddress);
    console.log("remote", socket.remoteAddress, socket.remoteFamily, socket.remotePort > 0);
    console.log("address", socket.address().address, socket.address().family);
    console.log("noDelay", socket.setNoDelay(true) === socket, socket.setNoDelay(false) === socket);
    console.log("keepAlive", socket.setKeepAlive(true, 1000) === socket);
    console.log("typeOfService", socket.setTypeOfService(16) === socket, socket.getTypeOfService());
    socket.setTimeout(0);
    console.log("timeout", socket.timeout);
    socket.write("ping");
  });
  socket.on("data", (chunk) => {
    console.log("data", String(chunk), socket.bytesRead, socket.bytesWritten);
    socket.end();
  });
  socket.on("close", (hadError) => {
    console.log("close", hadError, socket.destroyed, socket.readyState);
    server.close();
  });
});
