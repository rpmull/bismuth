#ifndef _MC_SYS_RANDOM_H
#define _MC_SYS_RANDOM_H
#include <stddef.h>
#define GRND_NONBLOCK 1
#define GRND_RANDOM 2
#define GRND_INSECURE 4
ssize_t getrandom(void *buf, size_t n, unsigned int flags);
int getentropy(void *buf, size_t n);
#endif
