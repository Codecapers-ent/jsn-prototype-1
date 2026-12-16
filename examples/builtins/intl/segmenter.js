// Intl.Segmenter: grapheme clusters, words and sentences.

const show = (granularity, text) => {
  const segmenter = new Intl.Segmenter("en", { granularity });
  const parts = [...segmenter.segment(text)].map((part) => {
    const mark = part.isWordLike === undefined ? "" : part.isWordLike ? "*" : "";
    return JSON.stringify(part.segment) + mark;
  });
  console.log(granularity, parts.join(" "));
};

show("grapheme", "é 🇦🇺🇳🇿 👩‍💻 क्ष 각");
show("word", "Don't stop: 3.14 is pi_value, isn't it? ש\"ס 가나 カタカナ");
show("sentence", "Mr. Smith left. He said \"Bye!\" Then he went.\nNew line here");

const segments = new Intl.Segmenter("en", { granularity: "word" }).segment("hello brave world");
console.log(segments.containing(7));
console.log(segments.containing(99));
console.log(new Intl.Segmenter().resolvedOptions());
console.log(Intl.Segmenter.supportedLocalesOf(["en-US", "en"]));

const iterator = segments[Symbol.iterator]();
console.log(Object.prototype.toString.call(iterator), iterator.next());

try {
  new Intl.Segmenter("en", { granularity: "line" });
} catch (error) {
  console.log(error.name, error.message);
}
