// A line comment.
/* A block comment. */
/** A documentation comment. */
/*
 * A block comment
 * over several lines.
 */
a /* between tokens */ + b // after code
f(/* empty */)
x = 1 /* a comment with a new line
*/ y = 2
z = 3 /* no new line */ ; w = 4
/* comment */ /* after comment */ v = 5
// a comment holding */ and /* and //
s = "// not a comment"
t = "/* not a comment */"
u = `// not a comment ${/* comment in a substitution */ 1}`
r = /\/\/ not a comment/
function g() {
  return /* no new line */ a
}
function h() {
  return /*
  */ a
}
// The last line is a comment with no line feed after it.
// end