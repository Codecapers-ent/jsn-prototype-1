// node:v8's queryObjects: how many live objects have a class's prototype in their prototype
// chain, the subclass's prototype among them, or each one inspected, with the checks of its
// arguments. The objects are all kept alive, since when a collection frees one that is no
// longer reachable differs between collectors. The ExperimentalWarning it emits once is
// printed from a listener, since node's default output holds the process id.
import { queryObjects } from "node:v8";

process.removeAllListeners("warning");
process.on("warning", (warning) => console.log("warning:", warning.name, warning.message));

class Point {
  constructor(x, y) {
    this.x = x;
    this.y = y;
  }
}
class Point3 extends Point {
  constructor(x, y, z) {
    super(x, y);
    this.z = z;
  }
}

const points = [new Point(1, 2), new Point(3, 4), new Point3(5, 6, 7)];
console.log(queryObjects(Point), queryObjects(Point3));
console.log(queryObjects(Point, { format: "summary" }).sort());
console.log(queryObjects(Point3, { format: "count" }), queryObjects(class Unused {}));
console.log(points.length);
for (const [ctor, options] of [[1], [{}], [Point, 1], [Point, { format: "list" }], [Point, null]]) {
  try {
    queryObjects(ctor, options);
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}
await new Promise((resolve) => setTimeout(resolve, 1));
