import { readFileSync } from "node:fs";
import { Currency, Invoice, type Line } from "./invoice.ts";

const lines: Line[] = JSON.parse(readFileSync("lines.json", "utf8"));
const invoice = new Invoice(Currency.AUD, lines);
console.log(String(invoice));
