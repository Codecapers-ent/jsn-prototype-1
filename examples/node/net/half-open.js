import net from "node:net";

const server = net.createServer({ allowHalfOpen: true }, (socket) => {
  let received = "";
  socket.on("data", (chunk) => {
    received += chunk;
  });
  socket.on("end", () => {
    console.log("server end", received, socket.readableEnded, socket.writableEnded);
    socket.end("reply after end");
  });
  socket.on("close", (hadError) => console.log("server close", hadError));
});
server.listen(0, "127.0.0.1", () => {
  const socket = net.connect(server.address().port, "127.0.0.1", () => {
    socket.end("request");
  });
  let received = "";
  socket.on("data", (chunk) => {
    received += chunk;
  });
  socket.on("end", () => console.log("client end", received));
  socket.on("close", (hadError) => {
    console.log("client close", hadError);
    server.close(() => console.log("server closed"));
  });
});
