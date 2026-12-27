// Behaviour: Bun.serve's WebSocket server, with messages and topics
//
// Upgrades a request, echoes text and bytes, and publishes to a topic.
//

const { promise: closed, resolve: done } = Promise.withResolvers()
const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  fetch(request, server) {
    return server.upgrade(request, { data: { name: "client" } }) ? undefined :
      new Response("no upgrade", { status: 400 })
  },
  websocket: {
    open(socket) {
      socket.subscribe("news")
      console.log("open", socket.data.name, socket.isSubscribed("news"))
    },
    message(socket, message) {
      socket.send(message)
      if (message === "publish") {
        server.publish("news", "to everyone")
      }
    },
    close(socket, code, reason) {
      console.log("closed", code, reason)
      done()
    },
  },
})
const client = new WebSocket("ws://127.0.0.1:" + server.port)
client.binaryType = "arraybuffer"
let count = 0
client.onopen = () => {
  client.send("text")
  client.send(new Uint8Array([1, 2, 3]))
  client.send("publish")
}
client.onmessage = ({ data }) => {
  console.log("client got", typeof data === "string" ? data : new Uint8Array(data).join())
  if (++count === 4) {
    client.close(1000, "bye")
  }
}
await closed
await server.stop(true)
