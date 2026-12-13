// The right side of `#x in` cannot be another `#x in`.
class A { #x; m() { #x in #x in this } }
