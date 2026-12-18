import net from "node:net";

const bound = new net.BoundSocket({ host: "127.0.0.1", port: 0 });
console.log("bound", bound.address().address, bound.address().family, bound.address().port > 0);
console.log("isPipe", bound.isPipe, bound.fd() > 0);
const server = net.createServer((socket) => socket.end("bound hello"));
server.listen(bound, () => {
  console.log("listening", server.address().address, server.address().port > 0);
  try {
    bound.fd();
  } catch (error) {
    console.log("adopted", error.code);
  }
  const socket = net.connect(server.address().port, "127.0.0.1");
  let received = "";
  socket.on("data", (chunk) => {
    received += chunk;
  });
  socket.on("close", () => {
    console.log("received", received);
    server.close(() => console.log("closed"));
  });
});
const spare = new net.BoundSocket({ host: "127.0.0.1", port: 0 });
spare.close();
try {
  spare.close();
} catch (error) {
  console.log("spare closed", error.code);
}
