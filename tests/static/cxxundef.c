/* cxxundef.c: built for x86_64-windows, it calls two C++ functions
 * (GNU-mangled names) that nothing defines. Linking it into a Windows
 * executable is an error naming both, rather than imports from
 * ucrtbase.dll that would stop the program from starting. */
void _Z3foov(void);
void *_Znwy(unsigned long long n);

int add3(int a, int b, int c) {
    _Z3foov();
    return _Znwy(8) != 0 ? a + b + c : 0;
}

int sw(int x) { return x; }
