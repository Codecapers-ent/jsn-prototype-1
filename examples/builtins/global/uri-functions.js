//
// encodeURI, encodeURIComponent, decodeURI and decodeURIComponent convert text to and from
// percent-encoded UTF-8. encodeURI keeps the characters that give a URI its structure, and
// encodeURIComponent encodes them too.
//

const text = "https://example.com/a path/?q=1&r=ü€😀#top"
console.log(encodeURI(text))
console.log(encodeURIComponent(text))
console.log(
  decodeURI(encodeURI(text)) === text,
  decodeURIComponent(encodeURIComponent(text)) === text,
)
console.log(decodeURI("%3B%2F%3F%41%20"), decodeURIComponent("%3B%2F%3F%41%20"))
console.log(
  encodeURIComponent("-_.!~*'()"),
  encodeURI(";,/?:@&=+$#"),
  encodeURIComponent(";,/?:@&=+$#"),
)
console.log(decodeURIComponent("%E2%82%AC"), decodeURIComponent("%f0%9f%98%80"))

for (const bad of ["%", "%zz", "%E2%82", "%C0%80", "%ED%A0%80"]) {
  try {
    decodeURIComponent(bad)
  } catch (error) {
    console.log(JSON.stringify(bad) + ": " + error.constructor.name)
  }
}
try {
  encodeURIComponent("\ud800")
} catch (error) {
  console.log("lone surrogate: " + error.constructor.name)
}
console.log(escape("a b+ü€"), unescape("%u20AC%20%FC"))
