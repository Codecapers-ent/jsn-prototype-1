// Behaviour: a UDP echo between two sockets
//
// Sends a datagram to a local echo socket over UDP and reads the reply.
//

import dgram from "node:dgram"

const server = dgram.createSocket("udp4")
server.on("message", (message, remote) => {
  server.send(message.toString().toUpperCase(), remote.port, remote.address)
})
server.bind(0, "127.0.0.1", () => {
  const client = dgram.createSocket("udp4")
  client.on("message", (message, remote) => {
    console.log(message.toString(), remote.family, remote.size)
    client.close()
    server.close()
  })
  client.send("echo me", server.address().port, "127.0.0.1")
})
