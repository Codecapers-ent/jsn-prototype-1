// Minimal ICU resource text parser: returns {map: Map, list: []} bodies.
export function parse_icu(text) {
  text = text.replace(/^﻿/, "")
  let i = 0
  const n = text.length
  function skip() {
    for (;;) {
      while (i < n && /\s/.test(text[i])) i++
      if (text.startsWith("//", i)) { while (i < n && text[i] !== "\n") i++; continue }
      if (text.startsWith("/*", i)) { i = text.indexOf("*/", i) + 2; continue }
      break
    }
  }
  function read_string() {
    let out = ""
    i++
    while (text[i] !== '"') {
      if (text[i] === "\\") {
        const c = text[i + 1]
        if (c === "u") { out += String.fromCharCode(parseInt(text.slice(i + 2, i + 6), 16)); i += 6; continue }
        out += c; i += 2; continue
      }
      out += text[i++]
    }
    i++
    return out
  }
  function read_word() {
    const start = i
    while (i < n && /[^\s{}:,"]/.test(text[i])) i++
    return text.slice(start, i)
  }
  function read_type() {
    // after ':'
    i++
    const t = read_word()
    return t
  }
  function body() {
    // at '{'
    i++
    const node = { map: new Map(), list: [] }
    for (;;) {
      skip()
      const c = text[i]
      if (c === "}") { i++; return node }
      if (c === ",") { i++; continue }
      if (c === "{") { node.list.push(body()); continue }
      if (c === ":") { read_type(); skip(); node.list.push(body()); continue }
      let key
      if (c === '"') {
        key = read_string()
        skip()
        if (text[i] !== "{" && text[i] !== ":") { node.list.push(key); continue }
      } else {
        key = read_word()
        skip()
        if (text[i] !== "{" && text[i] !== ":" && text[i] !== "(") {
          node.list.push(/^-?\d+$/.test(key) ? Number(key) : key)
          continue
        }
      }
      if (text[i] === "(") { while (text[i] !== ")") i++; i++; skip() }
      let type = null
      if (text[i] === ":") { type = read_type(); skip() }
      if (text[i] === "(") { while (text[i] !== ")") i++; i++; skip() }
      const child = body()
      if (type) child.type = type
      node.map.set(key, child)
    }
  }
  skip()
  const name = text[i] === '"' ? read_string() : read_word()
  skip()
  if (text[i] === ":") { read_type(); skip() }
  if (text[i] === "(") { while (text[i] !== ")") i++; i++; skip() }
  return { name, root: body() }
}
