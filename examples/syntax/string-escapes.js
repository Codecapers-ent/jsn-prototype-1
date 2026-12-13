// Every escape a string literal can hold.
"\b\f\n\r\t\v"
"\0"
"\x41\x7a\xFF"
"\u0041\u00e9\u20AC"
"\u{41}\u{1F600}\u{10FFFF}\u{0000000041}"
"\ud800"
"\udc00\ud800"
"\ud83d\ude00"
"\uD83D\uDE00"
"line \
continued"
"\a\c\d\e\g\'\"\\"
'it\'s "quoted"'
"tab	inside"
"\u2028\u2029"
"control \x01\x1f\x7f"
"é € 😀"
"no-break space   and byte order mark ﻿ in a string"
"line separator   and paragraph separator   in a string"
