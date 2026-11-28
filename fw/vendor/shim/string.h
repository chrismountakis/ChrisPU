// The ARM toolchain in the Docker image has no C library headers (the firmware is built -nostdlib). These are the few
// string functions the Xilinx drivers and FatFs use; they are implemented in fw/libc_min.c.
#ifndef SHIM_STRING_H
#define SHIM_STRING_H
#include <stddef.h>

void  *memcpy(void *d, const void *s, size_t n);
void  *memmove(void *d, const void *s, size_t n);
void  *memset(void *d, int c, size_t n);
int    memcmp(const void *a, const void *b, size_t n);
void  *memchr(const void *s, int c, size_t n);
size_t strlen(const char *s);
char  *strcpy(char *d, const char *s);
char  *strncpy(char *d, const char *s, size_t n);
int    strcmp(const char *a, const char *b);
int    strncmp(const char *a, const char *b, size_t n);
char  *strchr(const char *s, int c);
char  *strrchr(const char *s, int c);
char  *strcat(char *d, const char *s);

#endif
