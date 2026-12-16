//
// Uses type parameters on classes and methods, which jsn erases: a generic class with a default
// type argument, a class that extends a generic class with type arguments and implements
// interfaces, generic methods, a static generic method named `public` and a generic class
// expression.
//

interface Sized {
    size(): number;
}

interface Named {
    name(): string;
}

class Stack<T = number> {
    items: T[] = [];

    push(value: T): this {
        this.items.push(value);
        return this;
    }

    map<U>(change: (value: T) => U): U[] {
        const result: U[] = [];
        for (const item of this.items) {
            result.push(change(item));
        }
        return result;
    }

    static public<T>(value: T): string {
        return "public " + String(value);
    }
}

class NamedStack<T> extends Stack<T> implements Sized, Named {
    label: string = "stack";

    size(): number {
        return this.items.length;
    }

    name(): string {
        return this.label + " of " + this.size();
    }
}

class Numbers extends Array<number> {
    total(): number {
        let sum: number = 0;
        for (const value of this) {
            sum += value;
        }
        return sum;
    }
}

const Pair = class<A, B> {
    left: A;
    right: B;

    constructor(left: A, right: B) {
        this.left = left;
        this.right = right;
    }

    swap(): [B, A] {
        return [this.right, this.left];
    }
};

const stack: NamedStack<string> = new NamedStack();
stack.push("a").push("b");
console.log(stack.name(), stack.map(function (value: string): string {
    return value.toUpperCase();
}).join(""));
console.log(Stack.public(5));
const numbers: Numbers = new Numbers();
numbers.push(1, 2, 3);
console.log(numbers.total(), numbers instanceof Array);
console.log(new Pair(1, "one").swap());
