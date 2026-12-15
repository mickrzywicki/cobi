package main

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

// clean makes a backend string safe to print: one line of at most max runes without control or
// invisible characters. Everything the backend says comes from agents in the end, so the view runs
// every such string through here, even though cobi cleans them too.
func clean(s string, max int) string {
	var b strings.Builder
	for n := 0; len(s) > 0 && n < max; {
		r, size := utf8.DecodeRuneInString(s)
		s = s[size:]
		switch {
		case r == utf8.RuneError && size == 1: // not UTF-8, for example a raw C1 byte
			continue
		case r == '\n' || r == '\t':
			r = ' '
		case unicode.In(r, unicode.C, unicode.Zl, unicode.Zp): // C0, DEL, C1, bidi overrides, ...
			continue
		}
		b.WriteRune(r)
		n++
	}
	return b.String()
}
