// Behaviour: Bun.listen and Bun.connect, a TCP echo
//
// Sends text both ways over a loopback socket and prints each event's data.
//

const { promise, resolve } = Promise.withResolvers()
const listener = Bun.listen({
  hostname: "127.0.0.1",
  port: 0,
  socket: {
    data(socket, data) {
      socket.write("echo " + data.toString())
    },
  },
})
const socket = await Bun.connect({
  hostname: "127.0.0.1",
  port: listener.port,
  socket: {
    data(socket, data) {
      console.log(data instanceof Buffer, data.toString())
      socket.end()
    },
    close() {
      resolve("closed")
    },
  },
})
console.log(socket.write("hello"))
console.log(await promise)
listener.stop(true)
