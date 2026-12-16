//
// Uses ambient declarations, which jsn erases: `declare` before `var`, `let`, `const`,
// `function`, `class`, `enum`, `namespace` and `global`. They describe values that the program
// gets from elsewhere, so it only names them in types and `typeof` checks, which work whether or
// not the value exists.
//

declare const build_number: number | undefined;
declare let mode: "debug" | "release";
declare function report(message: string): void;
declare class Logger<T> {
    constructor(prefix: string);
    log(value: T): void;
    [key: string]: unknown;
}
declare enum Level { Low, High = 10 }
declare const enum Flag { On = 1 }
declare namespace Plugins {
    interface Plugin {
        name: string;
    }
    function register(plugin: Plugin): void;
    export const count: number;
}
declare global {
    var app_title: string | undefined;
}

type Reporter = typeof report;
type Entry = Plugins.Plugin;

const plugin: Entry = { name: "zip" };
const reporter: Reporter | undefined = undefined;
globalThis.app_title = "demo";

console.log(typeof build_number, typeof report, typeof Logger, typeof Plugins);
console.log(plugin.name, reporter === undefined, globalThis.app_title);
export {};
