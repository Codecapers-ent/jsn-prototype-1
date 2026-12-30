export enum Currency {
  AUD = "AUD",
  USD = "USD",
}

export interface Line {
  item: string;
  quantity: number;
  price: number;
}

export class Invoice {
  constructor(
    readonly currency: Currency,
    private readonly lines: Line[],
  ) {}

  total(): number {
    return this.lines.reduce((sum, line) => sum + line.quantity * line.price, 0);
  }

  toString(): string {
    return `${this.currency} ${this.total().toFixed(2)}`;
  }
}
