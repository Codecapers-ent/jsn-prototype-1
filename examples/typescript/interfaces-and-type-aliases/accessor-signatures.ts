//
// Uses `get` and `set` accessor signatures in an interface and an object type, which jsn erases,
// beside members named `get` and `set` that are not accessors: a property, a method and an
// optional method. A class and an object literal provide what the types describe.
//

interface Temperature {
    get celsius(): number;
    set celsius(value: number);
    get ["fahrenheit"](): number;
    get: number;
    set(value: number): void;
}

type ReadOnlyName = { get name(): string; set?(value: string): void };

class Thermometer implements Temperature {
    #celsius = 20;
    get = 1;
    get celsius(): number {
        return this.#celsius;
    }
    set celsius(value: number) {
        this.#celsius = value;
    }
    get fahrenheit(): number {
        return this.#celsius * 9 / 5 + 32;
    }
    set(value: number): void {
        this.get = value;
    }
}

const reading: Temperature = new Thermometer();
reading.celsius = 30;
reading.set(2);
const named: ReadOnlyName = { name: "probe" };
console.log(reading.celsius, reading.fahrenheit, reading.get, named.name);
