#include <stdio.h>
#include <stdlib.h>
#include <stdbool.h>
int main(void) {
    long n = 50000000;
    bool *s = malloc(n + 1);
    for (long i = 0; i <= n; i++) s[i] = true;
    long count = 0;
    for (long i = 2; i <= n; i++) {
        if (s[i]) { count++; for (long j = i * i; j <= n; j += i) s[j] = false; }
    }
    printf("%ld\n", count);
    return 0;
}
