// Runs a scripted text adventure: a state machine over rooms, an inventory and locked doors.
const rooms = {
  hall: {
    description: "a dusty hall",
    exits: { north: "library", east: "kitchen" },
    items: ["lamp"],
  },
  kitchen: {
    description: "a cold kitchen",
    exits: { west: "hall" },
    items: ["key", "bread"],
  },
  library: {
    description: "a dark library",
    exits: { south: "hall", up: "tower" },
    items: [],
    dark: true,
  },
  tower: {
    description: "the top of the tower, with a view of the sea",
    exits: { down: "library" },
    items: ["map"],
    locked: true,
  },
}

class Game {
  room = "hall"
  inventory = new Set()
  moves = 0
  state = "playing"

  look() {
    const room = rooms[this.room]
    if (room.dark && !this.inventory.has("lamp")) {
      return "It is too dark to see."
    }
    const items = room.items.length > 0 ? ` You see: ${room.items.join(", ")}.` : ""
    return `You are in ${room.description}. Exits: ${Object.keys(room.exits).join(", ")}.${items}`
  }

  go(direction) {
    const target = rooms[this.room].exits[direction]
    if (!target) {
      return `You cannot go ${direction}.`
    }
    if (rooms[target].locked) {
      if (!this.inventory.has("key")) {
        return "The door is locked."
      }
      rooms[target].locked = false
      this.room = target
      return `You unlock the door with the key. ${this.look()}`
    }
    this.room = target
    return this.look()
  }

  take(item) {
    const room = rooms[this.room]
    if (room.dark && !this.inventory.has("lamp")) {
      return "You fumble in the dark."
    }
    const position = room.items.indexOf(item)
    if (position === -1) {
      return `There is no ${item} here.`
    }
    room.items.splice(position, 1)
    this.inventory.add(item)
    if (item === "map") {
      this.state = "won"
    }
    return `Taken: ${item}.`
  }

  run(command) {
    if (this.state !== "playing") {
      return "The game is over."
    }
    this.moves++
    const [verb, ...rest] = command.trim().toLowerCase().split(/\s+/)
    const noun = rest.join(" ")
    switch (verb) {
      case "look":
        return this.look()
      case "go":
      case "walk":
        return this.go(noun)
      case "n": case "s": case "e": case "w":
        return this.go({ n: "north", s: "south", e: "east", w: "west" }[verb])
      case "take":
        return this.take(noun)
      case "inventory":
        return this.inventory.size === 0 ? "You carry nothing." : `You carry: ${[...this.inventory].join(", ")}.`
      case "quit":
        this.state = "quit"
        return "Goodbye."
      default:
        this.moves--
        return `I do not understand "${command}".`
    }
  }
}

const script = [
  "look", "inventory", "go north", "take lamp", "dance", "s", "take lamp", "go north", "look",
  "go up", "s", "e", "take key", "take bread", "inventory", "w", "n", "go up", "take map", "look",
]
const game = new Game()
for (const command of script) {
  console.log(`> ${command}`)
  console.log(game.run(command))
}
console.log(`Finished with state "${game.state}" after ${game.moves} moves.`)
