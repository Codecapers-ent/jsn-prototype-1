// Instantiation expressions, a function or class given type arguments without a call, and
// generic async arrow functions, which jsn erases to the function, class or arrow function.

function wrap<T>(value: T): { value: T } {
  return { value };
}

class Box<T> {
  readonly content: T;

  constructor(content: T) {
    this.content = content;
  }
}

const wrapNumber = wrap<number>;
console.log(wrapNumber(7));

const StringBox = Box<string>;
console.log(new StringBox("inside").content);

const load = async <T,>(value: T): Promise<T> => value;
load<string>("loaded").then((text) => console.log(text));

const makers = [wrap<boolean>, wrap<boolean>];
console.log(makers.length, makers[1](true));

const later = new Promise<void>((resolve) => resolve());
later.then(() => console.log("resolved"));

const values = [3, 1, 2].sort((x, y) => (x < y ? -1 : 1));
console.log(values);
