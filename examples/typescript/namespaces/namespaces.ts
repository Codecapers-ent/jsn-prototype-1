//
// Uses namespaces, which jsn builds into a function that runs once and sets the exported names
// as properties of the namespace's object: exported variables, functions and classes, names the
// namespace keeps to itself, a nested namespace, a dotted name, a namespace declared again to add
// members that reads the members of the first, and a namespace of types alone, which leaves
// nothing behind.
//

namespace Geometry {
    const scale = 2;
    export const origin = { x: 0, y: 0 };

    export function distance(x: number, y: number): number {
        return Math.sqrt(x * x + y * y) * scale;
    }

    export class Point {
        constructor(readonly x: number, readonly y: number) {}

        length(): number {
            return distance(this.x, this.y);
        }
    }

    export namespace Units {
        export const name = "metres";
    }
}

namespace Geometry {
    export function describe(point: Point): string {
        return point.length() + " " + Units.name + " from " + JSON.stringify(origin);
    }
}

namespace Shapes.Polygons {
    export let count = 0;

    export function add(): number {
        count += 1;
        return count;
    }
}

namespace Types {
    export interface Pair {
        first: number;
        second: number;
    }
}

const pair: Types.Pair = { first: 3, second: 4 };
console.log(Geometry.distance(pair.first, pair.second), Geometry.origin.x);
console.log(Geometry.describe(new Geometry.Point(3, 4)));
console.log(Object.keys(Geometry).join(","), Geometry.Units.name);
console.log(Shapes.Polygons.add(), Shapes.Polygons.add(), Shapes.Polygons.count);
console.log(typeof Geometry, "scale" in Geometry);
