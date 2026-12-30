// No "type" decides this file's format, and it has no import or export but one of types, so it is
// CommonJS.
export interface Sizes {
  [name: string]: [width: number, height: number];
}

const sizes: Sizes = { tile: [2, 3], door: [90, 200] };
exports.sizes = sizes satisfies Sizes;
exports.isCommonJs = typeof module === "object" && module.exports === exports;
