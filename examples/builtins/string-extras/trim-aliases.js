//
// The Annex B methods trimLeft and trimRight are the same function objects as trimStart and
// trimEnd, so their name is "trimStart" and "trimEnd". They remove white space and line
// terminators from one end of the string.
//

const padded = " \t\n ﻿ text  \r "
console.log(JSON.stringify(padded.trimLeft()), JSON.stringify(padded.trimRight()))
console.log(JSON.stringify(padded.trimStart()), JSON.stringify(padded.trimEnd()))
console.log(String.prototype.trimLeft === String.prototype.trimStart)
console.log(String.prototype.trimRight === String.prototype.trimEnd)
console.log(String.prototype.trimLeft.name, String.prototype.trimRight.name)
console.log(String.prototype.trimStart.name, String.prototype.trimEnd.name)
console.log(String.prototype.trimLeft.length, String.prototype.trimRight.length)
console.log(String.prototype.trimLeft.call(12), JSON.stringify("  ".trimRight()))
