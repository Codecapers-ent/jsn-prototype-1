// Behaviour: a TCP server and socket
//
// Sends text to a local echo server over TCP and reads it back.
//

import net from "node:net"

const server = net.createServer(socket => socket.pipe(socket))
server.listen(0, "127.0.0.1", () => {
  const socket = net.connect(server.address().port, "127.0.0.1", () => socket.end("echo me"))
  let received = ""
  socket.on("data", chunk => received += chunk)
  socket.on("close", () => {
    console.log(received)
    server.close()
  })
})
