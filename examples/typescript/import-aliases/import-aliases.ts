//
// Uses import aliases, which jsn builds into a `var` that holds what the dotted name holds:
// an alias of a namespace, of a nested namespace and of a member, at the top level and inside a
// namespace, and `export import`, which also makes the alias a member of the namespace's object.
//

namespace Shapes {
    export namespace Polygons {
        export class Square {
            sides = 4;
        }
        export const triangle = 3;
    }
    export function area(side: number): number {
        return side * side;
    }
}

import Polygons = Shapes.Polygons;
import area = Shapes.area;
import triangle = Shapes.Polygons.triangle;

namespace Drawing {
    import Square = Shapes.Polygons.Square;
    export import Kinds = Shapes.Polygons;
    export function describe(): string {
        return `square of ${new Square().sides} sides, triangle of ${Kinds.triangle}`;
    }
}

console.log(new Polygons.Square().sides, area(3), triangle);
console.log(Drawing.describe());
console.log(Drawing.Kinds === Shapes.Polygons, Object.keys(Drawing).join(","));
