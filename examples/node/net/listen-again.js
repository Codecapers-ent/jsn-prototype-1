// A server that listens again after it closes, one that names no host, and a listen on a server
// that is already listening.
import net from "node:net";

const server = net.createServer((socket) => socket.end(`from listen ${listens}\n`));
let listens = 0;

const listen = (...where) => new Promise((resolve) => server.listen(...where, resolve));
const close = () => new Promise((resolve) => server.close(resolve));

function read(port) {
  return new Promise((resolve, reject) => {
    let text = "";
    const socket = net.connect(port, "127.0.0.1");
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => (text += chunk));
    socket.on("end", () => resolve(text.trim()));
    socket.on("error", reject);
  });
}

for (const where of [[0], [0, "127.0.0.1"], [0]]) {
  listens += 1;
  await listen(...where);
  const { address, family, port } = server.address();
  console.log(address, family, await read(port));
  try {
    server.listen(0);
  } catch (error) {
    console.log(error.code, error.message);
  }
  await close();
  console.log("closed", server.listening, server.address());
}
