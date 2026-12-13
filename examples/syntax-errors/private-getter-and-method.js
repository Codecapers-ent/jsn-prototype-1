// A private name declared by a getter cannot also name a method.
class A { get #x() {} #x() {} }
