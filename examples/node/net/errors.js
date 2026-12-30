import net from "node:net";

const server = net.createServer();
server.listen(0, "127.0.0.1", () => {
  const port = server.address().port;
  const other = net.createServer();
  other.on("error", (error) => {
    console.log("listen error", error.code, error.syscall, error.address, error.port === port);
    console.log(error.message.replace(String(port), "PORT"), Object.keys(error).join(" "));
    server.close(() => console.log("closed"));
  });
  other.listen(port, "127.0.0.1");
});
const refused = net.connect(1, "127.0.0.1");
refused.on("error", (error) => {
  console.log("connect error", error.code, error.syscall, error.address, error.port);
});
try {
  net.connect(99999, "127.0.0.1");
} catch (error) {
  console.log("bad port", error.name, error.code);
}
const idle = net.createServer();
idle.close((error) => console.log("close idle", error.code));
