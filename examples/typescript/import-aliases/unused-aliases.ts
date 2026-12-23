//
// Import aliases that nothing reads as a value, which TypeScript leaves out of its JavaScript:
// an alias of a namespace of types alone, an alias used only in types, an alias shadowed by a
// parameter, and an alias read only through another alias. An alias read as a value, and an
// exported alias of a value, stay.
//

namespace Types {
    export interface Point {
        x: number;
        y: number;
    }
}

namespace Values {
    export const origin = { x: 0, y: 0 };
    export namespace Inner {
        export const depth = 2;
    }
}

namespace Uses {
    import T = Types;
    import V = Values;
    import Deep = V.Inner;
    import Unused = Values.Inner;
    export function show(point: T.Point): string {
        return `${point.x},${point.y} at depth ${Deep.depth}`;
    }
    export function shadow(Unused: number): number {
        return Unused + 1;
    }
    export import Origin = Values.origin;
}

console.log(Uses.show(Values.origin), Uses.shadow(1));
console.log(Object.keys(Uses).join(","), Uses.Origin === Values.origin);
