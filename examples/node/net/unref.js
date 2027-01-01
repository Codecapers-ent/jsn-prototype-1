//
// An unreferenced server, its sockets and unreferenced datagram sockets go on working while a
// timer keeps the program alive, and don't keep it alive themselves.
//
import net from "node:net"
import dgram from "node:dgram"

const server = net.createServer((socket) => {
  socket.unref()
  socket.on("data", (data) => {
    console.log("server got", String(data))
    socket.end("back")
  })
})
server.unref()
server.listen(0, "127.0.0.1", () => {
  const client = net.connect(server.address().port, "127.0.0.1", () => {
    console.log("connected")
    client.write("hello")
  })
  client.unref()
  client.on("data", (data) => console.log("client got", String(data)))
  client.on("close", () => {
    console.log("client closed")
    datagrams()
  })
})

function datagrams() {
  const receiver = dgram.createSocket("udp4", (message) => {
    console.log("got datagram", String(message))
    clearInterval(keep)
  })
  receiver.unref()
  receiver.bind(0, "127.0.0.1", () => {
    const sender = dgram.createSocket("udp4")
    sender.unref()
    sender.send("hi", receiver.address().port, "127.0.0.1")
  })
}

const keep = setInterval(() => {}, 1000)
process.on("exit", () => console.log("exit", server.listening))
