// Gathers the shape modules into one entry point with every form of re-export.
export { circleArea, default as circleFact } from "./circle.js"
export * from "./square.js"
export * as triangle from "./triangle.js"
export { triangleArea as area } from "./triangle.js"
export { default } from "./circle.js"
