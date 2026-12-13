// Uses String.raw to keep backslashes, as Windows paths and regular expression sources need.
const folder = "Documents"
// A backslash before ${ keeps the substitution as text, so the first line prints it unchanged.
console.log(String.raw`C:\Users\${folder}\new`)
console.log(String.raw`C:\Users\guest\ ${folder}\new`.replace(" ", ""))
console.log(String.raw`line\nbreak stays as two characters`.length)
console.log(String.raw`\u0041 is not decoded`)
console.log(String.raw({ raw: ["x", "y", "z"] }, 1, 2))
console.log(String.raw({ raw: "abc" }, "-", "+"))
const pattern = String.raw`\d+\.\d+`
console.log(pattern, new RegExp(pattern).test("version 3.14"))
