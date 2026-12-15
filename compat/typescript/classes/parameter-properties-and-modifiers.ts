// Parameter properties, access modifiers, readonly and override
//
// Classes: `constructor(private x: number)` makes a property, which only TypeScript does.

class Animal {
  protected sound = "..."
  constructor(public readonly name: string, private legs: number) {}
  describe(): string {
    return this.name + " has " + this.legs + " legs and says " + this.sound
  }
}

class Dog extends Animal {
  protected override sound = "woof"
  constructor(name: string) {
    super(name, 4)
  }
  override describe(): string {
    return "Dog: " + super.describe()
  }
}

const dog = new Dog("Rex")
console.log(dog.describe(), Object.keys(dog).join(","))
