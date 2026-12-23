/* DAGGER minimal freestanding runtime header.
 *
 * Syscalls go through ECALL (isa-encoding.md section 7.12): the number
 * is published last so it sits at hand-0 distance 0, arguments at fixed
 * distances 1..3, one return value published back to hand 0. Numbers
 * follow the Linux/RISC-V convention the Sail platform services:
 * write = 64, exit = 93; anything else returns -38 (ENOSYS).
 * The Sail console ignores the write fd and writes to stdout.
 */
#ifndef DAGGER_RUNTIME_H
#define DAGGER_RUNTIME_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Raw 3-argument syscall; returns the ECALL return value. */
long dagger_syscall3(long num, long a, long b, long c);

/* write(2)-shaped wrapper over syscall 64. */
long dagger_write(int fd, const void *buf, size_t count);
long write(int fd, const void *buf, size_t count);

/* exit over syscall 93; never returns. */
void dagger_exit(int code) __attribute__((noreturn));
void exit(int code) __attribute__((noreturn));
void _exit(int code) __attribute__((noreturn));

/* String/memory functions (runtime/string.c). Declared here so
 * freestanding code needs no libc headers; signatures match C.
 * __restrict__ spelling keeps the header C89-safe. */
void *memcpy(void *__restrict__ dst, const void *__restrict__ src, size_t n);
void *memmove(void *dst, const void *src, size_t n);
void *memset(void *__restrict__ dst, int c, size_t n);
int memcmp(const void *a, const void *b, size_t n);
size_t strlen(const char *s);
int strcmp(const char *a, const char *b);

#ifdef __cplusplus
}
#endif

#endif
