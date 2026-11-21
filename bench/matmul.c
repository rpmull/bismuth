#include <stdio.h>
#include <stdlib.h>
int main(void) {
    int n = 200;
    double *a = malloc(sizeof(double) * n * n), *b = malloc(sizeof(double) * n * n), *c = malloc(sizeof(double) * n * n);
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++) {
            a[i * n + j] = (double)((i * 31 + j * 17) % 101) / 101.0 - 0.5;
            b[i * n + j] = (double)((i * 13 + j * 29) % 97) / 97.0 - 0.5;
            c[i * n + j] = 0.0;
        }
    double sum = 0.0;
    for (int r = 0; r < 50; r++) {
        for (int i = 0; i < n * n; i++) c[i] = 0.0;
        for (int i = 0; i < n; i++)
            for (int k = 0; k < n; k++) {
                double aik = a[i * n + k];
                for (int j = 0; j < n; j++) c[i * n + j] += aik * b[k * n + j];
            }
        for (int i = 0; i < n * n; i++) sum += c[i];
        b[r * (n + 1)] += 1.0;
    }
    printf("%.6f %.6f %.6f\n", sum, c[0], c[n * n - 1]);
    return 0;
}
