package greet

import "testing"

func TestHello(t *testing.T) {
	for _, tc := range []struct{ name, want string }{
		{"", "hello, world"},
		{"Ada", "hello, Ada"},
	} {
		if got := Hello(tc.name); got != tc.want {
			t.Errorf("Hello(%q) = %q, want %q", tc.name, got, tc.want)
		}
	}
}
