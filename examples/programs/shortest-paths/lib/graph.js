//
// A weighted graph with named nodes, read from lines of text such as "A B 7" for an edge of weight
// 7 between A and B.
//

//
// A graph whose edges go both ways unless it is directed.
//
export class Graph {
  //
  // Each node's edges, as a Map from the neighbour's name to the weight.
  //
  #edges = new Map()

  //
  // Whether an edge goes only from its first node to its second.
  //
  directed

  //
  // Creates an empty graph.
  //
  constructor({ directed = false } = {}) {
    this.directed = directed
  }

  //
  // Adds the node when the graph does not have it yet.
  //
  addNode(name) {
    if (!this.#edges.has(name)) {
      this.#edges.set(name, new Map())
    }
  }

  //
  // Adds the edge, and the edge back when the graph is undirected. Throws a RangeError for a
  // negative or non-finite weight, which Dijkstra's algorithm cannot handle.
  //
  addEdge(from, to, weight) {
    if (!Number.isFinite(weight) || weight < 0) {
      throw new RangeError(`the edge ${from}-${to} has the weight ${weight}`)
    }
    this.addNode(from)
    this.addNode(to)
    this.#edges.get(from).set(to, weight)
    if (!this.directed) {
      this.#edges.get(to).set(from, weight)
    }
  }

  //
  // Returns the names of the nodes in the order they were added.
  //
  nodes() {
    return [...this.#edges.keys()]
  }

  //
  // Returns the [neighbour, weight] pairs of the node.
  //
  neighbours(name) {
    return [...(this.#edges.get(name) ?? [])]
  }

  //
  // Returns whether the graph has the node.
  //
  has(name) {
    return this.#edges.has(name)
  }

  //
  // Builds a graph from lines of "from to weight", skipping blank lines and lines that start
  // with #.
  //
  static parse(text, options) {
    const graph = new Graph(options)
    for (const rawLine of text.split("\n")) {
      const line = rawLine.trim()
      if (line === "" || line.startsWith("#")) {
        continue
      }
      const [from, to, weight] = line.split(/\s+/)
      if (to === undefined) {
        graph.addNode(from)
      } else {
        graph.addEdge(from, to, Number(weight))
      }
    }
    return graph
  }
}
