//
// Finds shortest paths in a graph with Dijkstra's algorithm: the distance from a start node to
// every node, and the path to one of them.
//

import { PriorityQueue } from "./priority-queue.js"

//
// Returns the distances from the start to every node, Infinity for a node it cannot reach, and
// the node before each one on its shortest path. Equal distances are broken by node name, so the
// paths are the same on every run.
//
export function shortestPaths(graph, start) {
  if (!graph.has(start)) {
    throw new RangeError(`the graph has no node ${start}`)
  }
  const distances = new Map(graph.nodes().map((name) => [name, Infinity]))
  const previous = new Map()
  const settled = new Set()
  distances.set(start, 0)
  const queue = new PriorityQueue((left, right) => {
    if (left.distance !== right.distance) {
      return left.distance - right.distance
    }
    return Number(left.name > right.name) - Number(left.name < right.name)
  })
  queue.push({
    name: start,
    distance: 0,
  })
  let visits = 0
  while (queue.size > 0) {
    const { name, distance } = queue.pop()
    if (settled.has(name)) {
      continue
    }
    settled.add(name)
    visits += 1
    for (const [neighbour, weight] of graph.neighbours(name)) {
      const candidate = distance + weight
      const known = distances.get(neighbour)
      const isShorter = candidate < known
      const isEqualButEarlierName = candidate === known && name < previous.get(neighbour)
      if (isShorter || isEqualButEarlierName) {
        distances.set(neighbour, candidate)
        previous.set(neighbour, name)
        queue.push({
          name: neighbour,
          distance: candidate,
        })
      }
    }
  }
  return {
    distances,
    previous,
    visits,
  }
}

//
// Returns the nodes of the shortest path from the start of the result to the target, or an empty
// array when the target cannot be reached.
//
export function pathTo(result, target) {
  if (result.distances.get(target) === Infinity) {
    return []
  }
  const path = [target]
  while (result.previous.has(path[0])) {
    path.unshift(result.previous.get(path[0]))
  }
  return path
}
