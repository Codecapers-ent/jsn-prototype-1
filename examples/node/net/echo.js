import net from "node:net";

const server = net.createServer((socket) => {
  socket.on("data", (chunk) => socket.write(chunk));
  socket.on("end", () => socket.end());
});
server.listen(0, "127.0.0.1", () => {
  const address = server.address();
  console.log("listening", address.address, address.family, address.port > 0);
  const socket = net.connect(address.port, "127.0.0.1", () => {
    console.log("connected", socket.remoteAddress, socket.remoteFamily);
    socket.end("echo me");
  });
  let received = "";
  socket.on("data", (chunk) => {
    received += chunk;
  });
  socket.on("close", (hadError) => {
    console.log("received", received, "hadError", hadError);
    server.close(() => console.log("server closed"));
  });
});
