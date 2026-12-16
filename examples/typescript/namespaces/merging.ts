//
// Uses namespaces that add to a function, a class and an enum of the same name, exported
// destructured variables, and a namespace inside a namespace that adds to an enum of the outer
// one.
//

function greet(name: string): string {
    return greet.prefix + name;
}

namespace greet {
    export const prefix = "Hello, ";
}

class Counter {
    count = Counter.start;
}

namespace Counter {
    export const start = 5;
}

enum Level {
    Low,
    High,
}

namespace Level {
    export function parse(text: string): Level {
        return text === "high" ? Level.High : Level.Low;
    }
}

namespace Settings {
    export const { width, height: [height, depth] } = { width: 3, height: [4, 5] };
}

namespace Outer {
    export enum Tone {
        Soft = 7,
    }

    export namespace Tone {
        export const loudest = Tone.Soft * 2;
    }
}

function local(): number {
    return Outer.Tone.loudest + Outer.Tone.Soft;
}

console.log(greet("world"), new Counter().count);
console.log(Level.parse("high"), Level.parse("low"), Level[1]);
console.log(Settings.width, Settings.height, Settings.depth, local());
