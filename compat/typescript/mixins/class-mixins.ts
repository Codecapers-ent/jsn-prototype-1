// Mixins built from class expressions
//
// Mixins: a constructor type and a function that returns a class that extends its argument.

type Constructor<Type = {}> = new (...args: any[]) => Type

function Scale<Base extends Constructor>(base: Base) {
  return class Scaling extends base {
    scale = 1
    setScale(scale: number): void {
      this.scale = scale
    }
  }
}

function Timestamped<Base extends Constructor>(base: Base) {
  return class extends base {
    timestamp = 42
  }
}

class Sprite {
  constructor(public name: string) {}
}

const EightBitSprite = Timestamped(Scale(Sprite))
const sprite = new EightBitSprite("bird")
sprite.setScale(0.8)
console.log(sprite.name, sprite.scale, sprite.timestamp, sprite instanceof Sprite)
