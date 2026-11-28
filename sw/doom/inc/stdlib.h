#ifndef MINI_STDLIB_H
#define MINI_STDLIB_H
#include <stddef.h>
#define EXIT_SUCCESS 0
#define EXIT_FAILURE 1
#define RAND_MAX 32767
void *malloc(size_t n);
void *calloc(size_t n, size_t sz);
void *realloc(void *p, size_t n);
void free(void *p);
void exit(int code);
void abort(void);
int abs(int x);
long labs(long x);
int atoi(const char *s);
double atof(const char *s);
int system(const char *cmd);
char *getenv(const char *name);
int rand(void);
void srand(unsigned s);
void qsort(void *base, size_t n, size_t sz, int (*cmp)(const void *, const void *));
#endif
