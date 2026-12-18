import net from "node:net";

const server = net.createServer((socket) => {
  socket.on("error", () => {});
});
server.listen(0, "127.0.0.1", () => {
  const socket = net.connect(server.address().port, "127.0.0.1");
  socket.setTimeout(50, () => {
    console.log("timeout callback", socket.timeout);
    socket.destroy();
  });
  socket.on("timeout", () => console.log("timeout event"));
  socket.on("close", (hadError) => {
    console.log("close", hadError);
    server.close(() => console.log("server closed"));
  });
});
