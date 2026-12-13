// Function declarations and expressions: parameters with defaults and rest, async functions,
// generators and async generators.
function empty() {}
function one(a) { return a }
function many(a, b, c,) { return a + b + c }
function defaults(a = 1, b = a + 1, { c } = {}, [d] = []) {}
function rest(a, ...others) {}
function nested() {
  function inner() {
    return function () {}
  }
  return inner
}
const expression = function () {}
const named = function name() { return name }
async function asynchronous() { await promise }
function* generator() { yield 1; yield* other() }
async function* asyncGenerator() { for await (const x of source) yield x }
const asyncExpression = async function () {}
const generatorExpression = function* () {}
const asyncGeneratorExpression = async function* named() {}
function arguments_() { return arguments.length }
function hoisted() { return later(); function later() { return 1 } }
function withDirective() {
  "use strict"
  return this
}
function withDirectives() {
  'use strict';
  "another directive"
  return 1
}
function notDirective() {
  ("in parentheses")
  "after a statement"
}
;(function iife() {})()
;(async () => {})()
!function () {}()
new function () {}
