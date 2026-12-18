//
// Namespaces whose only members are ambient declarations. TypeScript counts an ambient variable,
// function, class or enum as a value of the namespace, so it still makes the namespace's object,
// though it holds nothing. A namespace of interfaces, type aliases and ambient namespaces of types
// alone is erased.
//

namespace Settings {
    declare var theme: string;
    declare function load(): void;
}

namespace Shapes {
    export declare class Circle {
        radius: number;
    }
    declare const enum Kind {
        Round,
    }
}

namespace Outer {
    declare namespace Inner {
        var depth: number;
    }
}

namespace Types {
    interface Point {
        x: number;
    }
    type Pair = [number, number];
    declare namespace Nested {
        type Name = string;
    }
}

console.log(typeof Settings, Object.keys(Settings).length);
console.log(typeof Shapes, Object.keys(Shapes).length);
console.log(typeof Outer);
console.log(typeof Types);
