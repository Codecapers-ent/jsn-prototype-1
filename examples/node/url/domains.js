//
// International domain names, in URLs, domainToASCII, domainToUnicode and URLPattern.
//
import url from "node:url";

const names = ["münchen.de", "MÜNCHEN.de", "faß.de", "ﬁsh.com", "ﬃ.com", "Ⅷ.com", "①.com", "㎏.com", "½.com", "ŉ.com", "ǆ.com", "ᾳ.gr", "ΣΊΣΥΦΟΣ.gr",
    "İstanbul.tr", "日本語。jp", "日本語．jp", "日本語｡jp", "ab\u00adc.de", "a\u200bü.de", "ü\u200d.de", "نامه\u200cای.com", "क्\u200dष.in", "क्\u200cष.in",
    "a\u200cü.de", "\u0301ü.de", "אבג.il", "אב1ג.il", "1אב.il", "aאב.il", "אבa.il", "אב1٣.il", "٣אב.il", "xn--mnchen-3ya.de", "XN--MNCHEN-3YA.de",
    "ü.xn--mnchen-3ya.de", "ü.xn--a.de", "ü.xn--a-.de", "ü.xn--.de", "ü.xn--fa-hia.de", "ü.xn--zca.de", "ü.xn--MNCHEN-3YA.de", "xn--a.de", "ü.xn--xn---epa.de",
    "ü_.de", "-ü-.de", "ü--ü.de", "..ü..", "ü.1.2", "ü b.de", "ü%62.de", "ü@b", "ü:80", "ü/x", "ü?x", "１２７.０.０.１", "0x7f.1", "[::1]", "[::1", "",
    "\ud800ü.de", "\ufffdü.de", "\ue000ü.de", "\u{1f600}.com", "\u{e0100}ü.de", "\u{40000}ü.de", "a".repeat(70) + ".de", "ü".repeat(70) + ".de", "ｇｏ.com", "℡.com",
    "⒈com", "a≠ü.com", "\u2024ü", "ẞ.de", "Å.de", "A\u030a.de", "가.kr", "\u1100\u1161.kr", "ـü.com", "㋿.jp", "ꭰ.us", "Ꭰ.us"];
const lines = [];
for (const name of names) {
    let host;
    try {
        host = new URL(`http://${name}/`).host;
    } catch (error) {
        host = error.code;
    }
    lines.push(`${JSON.stringify(name.slice(0, 30))} ${host} ${url.domainToASCII(name)} ${url.domainToUnicode(name)}`);
}
for (const name of ["ﬁsh.com", "ü.com", "Ü.Com", "a b.com", "xn--a.com", "日本。jp"]) {
    try {
        lines.push(`pattern ${name} ${new URLPattern({ hostname: name }).hostname}`);
    } catch (error) {
        lines.push(`pattern ${name} ${error.name}`);
    }
}
// Every mapping of the tables' low blocks, as one number.
let sum = 0;
for (let point = 0x80; point < 0x3400; point++) {
    for (const character of url.domainToASCII(`a${String.fromCodePoint(point)}b`)) {
        sum = (sum * 31 + character.codePointAt(0)) % 1000003;
    }
}
lines.push(`sum ${sum}`);
console.log(lines.join("\n"));
