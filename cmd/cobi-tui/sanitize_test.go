package main

import "testing"

func TestClean(t *testing.T) {
	for _, c := range []struct {
		name, in string
		max      int
		want     string
	}{
		{"plain text", "bundle install ✓ zażółć", 100, "bundle install ✓ zażółć"},
		{"color sequence", "\x1b[31mred\x1b[0m", 100, "[31mred[0m"},
		{"cursor moves and clear", "a\x1b[2J\x1b[Hb", 100, "a[2J[Hb"},
		{"OSC 52 clipboard", "x\x1b]52;c;cm0gLXJm\x07y", 100, "x]52;c;cm0gLXJmy"},
		{"title sequence with ST", "\x1b]0;owned\x1b\\ok", 100, "]0;owned\\ok"},
		{"carriage return overwrite", "rm -rf /\rls      ", 100, "rm -rf /ls      "},
		{"newline and tab become spaces", "a\nb\tc", 100, "a b c"},
		{"other C0 and DEL", "a\x00b\x08c\x7fd", 100, "abcd"},
		{"C1 as UTF-8", "a\u009b31mb\u009dc\u0090d", 100, "a31mbcd"},
		{"C1 as raw bytes", "a\x9b31mb\x9dc\x90d", 100, "a31mbcd"},
		{"broken UTF-8", "a\xc3(b\xff", 100, "a(b"},
		{"bidi override and zero width", "a\u202eb\u200bc\ufeff", 100, "abc"},
		{"line and paragraph separators", "a\u2028b\u2029c", 100, "abc"},
		{"capped in runes", "żółćżółć", 3, "żół"},
		{"cap counts what is kept", "\x1b\x1b\x1babcd", 3, "abc"},
		{"zero cap", "abc", 0, ""},
	} {
		if got := clean(c.in, c.max); got != c.want {
			t.Errorf("%s: clean(%q, %d) = %q, want %q", c.name, c.in, c.max, got, c.want)
		}
	}
}
