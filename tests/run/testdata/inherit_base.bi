// the base struct for inherit_defaults_module.bi: its field defaults use
// names only this module sees
const N = 5;

struct Inner { int v = 1; }

struct S {
    int x = N;
    Inner i = Inner {};

    virtual fn f(view self) : int { 0 }
}
