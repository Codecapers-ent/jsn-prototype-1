// node:internal/globals/buffer: the Buffer global, node:buffer's Buffer, as node gives it.
import { Buffer } from "node:buffer";

Object.defineProperty(globalThis, "Buffer", { value: Buffer, writable: true, enumerable: false, configurable: true });
