// Behaviour: HTMLRewriter, changing a page
//
// Changes elements, attributes, text and comments, in a string and in a Response.
//

const rewriter = new HTMLRewriter()
  .on("a[href]", {
    element(element) {
      element.setAttribute("href", element.getAttribute("href").toUpperCase())
      element.append("!", { html: false })
      console.log(element.tagName, [...element.attributes].join())
    },
  })
  .on("p", {
    text(chunk) {
      if (!chunk.lastInTextNode) {
        chunk.replace(chunk.text + "?")
      }
    },
    comments(comment) {
      comment.remove()
    },
  })
const html = "<p>text<!-- gone --></p><a href=\"x\">link</a>"
console.log(rewriter.transform(html))
console.log(await rewriter.transform(new Response(html)).text())
