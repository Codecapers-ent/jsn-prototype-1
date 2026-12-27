// Behaviour: Bun.udpSocket, sending one packet
//
// Sends a datagram between two loopback sockets.
//

const { promise, resolve } = Promise.withResolvers()
const receiver = await Bun.udpSocket({
  hostname: "127.0.0.1",
  socket: {
    data(socket, data, port, address) {
      resolve([data.toString(), port === sender.port, address])
    },
  },
})
const sender = await Bun.udpSocket({ hostname: "127.0.0.1" })
console.log(sender.send("packet", receiver.port, "127.0.0.1"))
console.log((await promise).join())
sender.close()
receiver.close()
console.log(sender.closed)
