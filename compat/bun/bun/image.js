// Behaviour: Bun.Image, reading and resizing a picture
//
// Reads a PNG's size, resizes it and changes its format.
//

const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwAD" +
  "hgGAWjR9awAAAABJRU5ErkJggg==", "base64")
const show = async picture => {
  const { width, height, format } = await new Bun.Image(picture).metadata()
  console.log(width, height, format)
}
await show(png)
await show(await new Bun.Image(png).resize(4, 2, { fit: "fill" }).png().bytes())
await show(await new Bun.Image(png).webp().bytes())
