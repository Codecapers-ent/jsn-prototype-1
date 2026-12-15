//
// Intl.getCanonicalLocales: language tags in their canonical case and order, with aliases
// replaced and duplicates removed, and the errors for tags that are not well formed. Also the
// currencies and units Intl.supportedValuesOf lists. Only English locales are used, because jsn
// formats for English only.
//

const show = (label, run) => {
  try {
    console.log(label, run())
  } catch (error) {
    console.log(label, `${error.name}: ${error.message}`)
  }
}

show("canonical:", () => Intl.getCanonicalLocales(["EN-us", "en-gb", "en-US", "en-Latn-us"]))
show("extensions:", () => Intl.getCanonicalLocales("en-US-u-nu-latn-ca-gregory-x-private"))
show("aliases:", () => Intl.getCanonicalLocales(["en-UK", "en-840", "iw", "tl"]))
show("one string:", () => Intl.getCanonicalLocales("en"))
show("nothing:", () => Intl.getCanonicalLocales())
show("not a tag:", () => Intl.getCanonicalLocales("en-"))
show("too short:", () => Intl.getCanonicalLocales("e"))
show("not a string:", () => Intl.getCanonicalLocales([42]))
show("null:", () => Intl.getCanonicalLocales(null))

show("currencies:", () => Intl.supportedValuesOf("currency").slice(0, 6))
show("units:", () => Intl.supportedValuesOf("unit").length)
show("bad key:", () => Intl.supportedValuesOf("colour"))
show("tag:", () => Object.prototype.toString.call(Intl))
show("own functions:", () => [typeof Intl.getCanonicalLocales, Intl.getCanonicalLocales.length])
