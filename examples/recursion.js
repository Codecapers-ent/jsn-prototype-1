function main() {
  console.log("ping and pong call each other until the stack runs out")
  ping()
}

function ping() {
  console.log("ping")
  pong()
}

function pong() {
  console.log("pong")
  ping()
}

main()
