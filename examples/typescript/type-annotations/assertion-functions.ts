//
// Uses assertion signatures, which jsn erases: `asserts value` and `asserts value is Type` as the
// return type of a function, a method and a function type, and `asserts this is Type`. A call
// that throws shows the check still runs once the types are gone.
//

function assert(condition: unknown, message: string): asserts condition {
    if (!condition) {
        throw new Error(message);
    }
}

function assertText(value: unknown): asserts value is string {
    assert(typeof value === "string", "not text");
}

const assertCount: (value: unknown) => asserts value is number = (value) => {
    assert(typeof value === "number", "not a number");
};

class Box {
    content: unknown = "label";
    assertFull(): asserts this is { content: string } {
        assertText(this.content);
    }
}

const input: unknown = "ready";
assertText(input);
console.log(input.toUpperCase());
const box: Box = new Box();
box.assertFull();
console.log(box.content.length);
try {
    assertCount("seven");
} catch (error) {
    console.log("caught:", (error as Error).message);
}
