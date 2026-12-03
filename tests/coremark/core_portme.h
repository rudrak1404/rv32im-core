/* core_portme.h - CoreMark port for the rv32im core on tb_top (simulation).
 *
 * Written for this repo after third_party/coremark/barebones/core_portme.h
 * (EEMBC, Apache License 2.0), which lists what a port has to define.
 *
 *   time     the cycle CSR (rdcycle): one tick = one core clock cycle
 *   output   byte stores to the testbench console at 0x1000_0000
 *   memory   static (MEM_STATIC); no malloc, no stdio, no floating point
 *
 * A simulation runs far shorter than the 10 s CoreMark asks for, so the
 * result is not a certified CoreMark score; scripts/coremark_run.py turns the
 * tick count into CoreMark/MHz.
 */
#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#define HAS_FLOAT        0
#define HAS_TIME_H       0
#define USE_CLOCK        0
#define HAS_STDIO        0
#define HAS_PRINTF       0
#define MAIN_HAS_NOARGC  1
#define MAIN_HAS_NORETURN 0
#define MULTITHREAD      1
#define USE_PTHREAD      0
#define USE_FORK         0
#define USE_SOCKET       0
#define SEED_METHOD      SEED_VOLATILE
#define MEM_METHOD       MEM_STATIC
#define MEM_LOCATION     "STATIC"

#ifdef __GNUC__
#define COMPILER_VERSION "GCC"__VERSION__
#else
#define COMPILER_VERSION "unknown"
#endif
#ifndef FLAGS_STR
#define FLAGS_STR "unknown"
#endif
#define COMPILER_FLAGS FLAGS_STR

typedef signed short   ee_s16;
typedef unsigned short ee_u16;
typedef signed int     ee_s32;
typedef unsigned char  ee_u8;
typedef unsigned int   ee_u32;
typedef ee_u32         ee_ptr_int;
typedef ee_u32         ee_size_t;
#ifndef NULL
#define NULL ((void *)0)
#endif

#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x)-1) & ~3))

#define CORETIMETYPE ee_u32
typedef ee_u32 CORE_TICKS;

/* Ticks per second, only for CoreMark's own "Total time" line: the clock the
 * sky130hd layout closed at (10 ns). */
#define EE_TICKS_PER_SEC 100000000u

#if !defined(PROFILE_RUN) && !defined(PERFORMANCE_RUN) && !defined(VALIDATION_RUN)
#define PERFORMANCE_RUN 1
#endif

extern ee_u32 default_num_contexts;

typedef struct CORE_PORTABLE_S {
  ee_u8 portable_id;
} core_portable;

void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);

int ee_printf(const char *fmt, ...);

#endif /* CORE_PORTME_H */
