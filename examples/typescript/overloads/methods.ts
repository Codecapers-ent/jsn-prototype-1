//
// Uses overload signatures on methods and constructors, which jsn erases: a class whose
// constructor and methods have several signatures before the one implementation, a static
// overloaded method, and signatures that end at a line break with no `;`.
//

class Temperature {
    degrees: number;

    constructor(degrees: number);
    constructor(text: string);
    constructor(input: number | string) {
        if (typeof input === "string") {
            this.degrees = Number.parseFloat(input);
        } else {
            this.degrees = input;
        }
    }

    add(other: Temperature): Temperature
    add(degrees: number): Temperature
    add(other: Temperature | number): Temperature {
        if (typeof other === "number") {
            return new Temperature(this.degrees + other);
        }
        return new Temperature(this.degrees + other.degrees);
    }

    static parse(text: string): Temperature;
    static parse(texts: string[]): Temperature[];
    static parse(input: string | string[]): Temperature | Temperature[] {
        if (Array.isArray(input)) {
            return input.map(function (text: string) {
                return new Temperature(text);
            });
        }
        return new Temperature(input);
    }

    toString(): string {
        return this.degrees + " degrees";
    }
}

const warm = new Temperature("21.5");
const warmer = warm.add(3).add(new Temperature(1));
console.log(String(warm), String(warmer));
console.log(Temperature.parse(["1", "2"]).map(String).join(" and "));
console.log(String(Temperature.parse("40")));
console.log(Object.getOwnPropertyNames(Temperature.prototype).join(","));
console.log(Temperature.length, warm.add.length);
