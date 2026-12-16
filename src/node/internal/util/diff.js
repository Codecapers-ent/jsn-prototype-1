//
// node:internal/util/diff, node's util.diff. The code is node's own lib/internal/util/diff.js
// from v26.15.0, with its primordials from node:internal/primordials. docs/node-modules.md
// explains how built-in modules work.
//

import primordials from "node:internal/primordials";

const {
  ArrayIsArray,
  ArrayPrototypeReverse,
} = primordials;

import {
  validateStringArray,
  validateString,
} from "node:internal/errors";
import {
  myersDiff,
} from "node:internal/assert/myers_diff";

function validateInput(value, name) {
  if (!ArrayIsArray(value)) {
    validateString(value, name);
    return;
  }

  validateStringArray(value, name);
}

/**
 * Generate a difference report between two values
 * @param {Array | string} actual - The first value to compare
 * @param {Array | string} expected - The second value to compare
 * @returns {Array} - An array of differences between the two values.
 *   The returned data is an array of arrays, where each sub-array has two elements:
 *   1. The operation to perform: -1 for delete, 0 for no-op, 1 for insert
 *   2. The value to perform the operation on
 */
function diff(actual, expected) {
  if (actual === expected) {
    return [];
  }

  validateInput(actual, 'actual');
  validateInput(expected, 'expected');

  return ArrayPrototypeReverse(myersDiff(actual, expected));
}

export {
  diff,
};
