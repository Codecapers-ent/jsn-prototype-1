//
// Uses index signatures, which jsn erases: in a class, also after `static` and `readonly`, and in
// an interface and an object type, beside a computed method name in a class, which jsn keeps.
//

class Settings {
    [key: string]: unknown;
    static [name: string]: number | (() => string);
    static label(): string {
        return "settings";
    }
    ["describe"](): string {
        return Object.keys(this).join(",");
    }
}

class Row {
    readonly [index: number]: string;
    constructor(values: string[]) {
        Object.assign(this, values);
    }
}

interface Counts {
    [word: string]: number;
}

function count(words: string[]): Counts {
    const counts: Counts = {};
    for (const word of words) {
        counts[word] = (counts[word] ?? 0) + 1;
    }
    return counts;
}

const lookup: { [code: number]: string } = { 200: "ok", 404: "missing" };
const settings: Settings = new Settings();
settings.theme = "dark";
settings.size = 3;
const row: Row = new Row(["a", "b"]);

console.log(settings.describe(), Settings.label(), row[0], row[1]);
console.log(JSON.stringify(count(["a", "b", "a"])), lookup[404]);
