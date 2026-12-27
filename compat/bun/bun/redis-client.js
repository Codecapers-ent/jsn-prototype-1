// Behaviour: Bun.RedisClient, over the Redis protocol
//
// Answers a client with a small server of its own, so it needs no Redis.
//

const seen = []
const listener = Bun.listen({
  hostname: "127.0.0.1",
  port: 0,
  socket: {
    data(socket, data) {
      const [command, key] = data.toString().split("\r\n").filter(part => part && !/^[*$]\d/.test(part))
      seen.push(command)
      if (command === "HELLO") {
        socket.write("%1\r\n$6\r\nserver\r\n$5\r\nredis\r\n")
      } else if (command === "GET") {
        socket.write(key === "none" ? "_\r\n" : "$5\r\nvalue\r\n")
      } else if (command === "INCR") {
        socket.write(":7\r\n")
      } else {
        socket.write("-ERR unknown\r\n")
      }
    },
  },
})
const client = new Bun.RedisClient("redis://127.0.0.1:" + listener.port)
console.log(await client.get("key"))
console.log(await client.get("none"))
console.log(await client.incr("count"), client.connected)
await client.send("NOPE", []).catch(error => console.log(error.message))
client.close()
console.log(seen.join(), client.connected)
listener.stop(true)
