/* core_portme.c - CoreMark port for the rv32im core on tb_top (simulation).
 * See core_portme.h. Seeds as in third_party/coremark/barebones/core_portme.c
 * (EEMBC, Apache License 2.0).
 */
#include <stdarg.h>
#include "coremark.h"
#include "core_portme.h"

#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

ee_u32 default_num_contexts = 1;

/* ------------------------------------------------------------------------ */
/* Timing: the low word of the cycle counter (wraps after 2^32 cycles, far
 * longer than any run here) */

static CORETIMETYPE start_time_val, stop_time_val;

static inline ee_u32 read_cycle(void) {
  ee_u32 c;
  __asm__ volatile("rdcycle %0" : "=r"(c));
  return c;
}

/* POWER_WINDOW builds mark the timed part on the testbench scratch register
 * (0x1000_0010), so tb_top +dump_window records switching activity for
 * exactly that part and ends the run at its end. */
#ifdef POWER_WINDOW
#define SCRATCH ((volatile ee_u32 *)0x10000010u)
#define MARK(v) (*SCRATCH = (v))
#else
#define MARK(v) ((void)0)
#endif

void start_time(void) { MARK(0xC0DE0001u); start_time_val = read_cycle(); }
void stop_time(void)  { stop_time_val = read_cycle(); MARK(0xC0DE0002u); }
CORE_TICKS get_time(void) { return (CORE_TICKS)(stop_time_val - start_time_val); }
secs_ret time_in_secs(CORE_TICKS ticks) { return ((secs_ret)ticks) / (secs_ret)EE_TICKS_PER_SEC; }

void portable_init(core_portable *p, int *argc, char *argv[]) {
  (void)argc;
  (void)argv;
  if (sizeof(ee_ptr_int) != sizeof(ee_u8 *))
    ee_printf("ERROR! Please define ee_ptr_int to a type that holds a pointer!\n");
  if (sizeof(ee_u32) != 4)
    ee_printf("ERROR! Please define ee_u32 to a 32b unsigned type!\n");
  p->portable_id = 1;
}

void portable_fini(core_portable *p) { p->portable_id = 0; }

/* ------------------------------------------------------------------------ */
/* Output: one byte store per character to the testbench console */

#define CONSOLE ((volatile unsigned char *)0x10000000u)

static void put_char(char c) { *CONSOLE = (unsigned char)c; }

static int put_str(const char *s) {
  int n = 0;
  while (*s) { put_char(*s++); n++; }
  return n;
}

/* Unsigned value in base 10 or 16, right-aligned in width, padded with pad */
static int put_uint(unsigned long v, unsigned base, int upper, int width, char pad) {
  char buf[12];
  int  len = 0, n = 0;
  const char *digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
  do { buf[len++] = digits[v % base]; v /= base; } while (v);
  for (; width > len; width--) { put_char(pad); n++; }
  while (len) { put_char(buf[--len]); n++; }
  return n;
}

/* The conversions CoreMark uses: %d %i %u %x %X %s %c %%, with an optional
 * '0' flag, a width and an 'l' modifier (long is 32 bits here) */
int ee_printf(const char *fmt, ...) {
  va_list ap;
  int n = 0;
  va_start(ap, fmt);
  for (; *fmt; fmt++) {
    if (*fmt != '%') { put_char(*fmt); n++; continue; }
    fmt++;
    char pad = ' ';
    int  width = 0;
    if (*fmt == '0') { pad = '0'; fmt++; }
    while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
    while (*fmt == 'l') fmt++;
    switch (*fmt) {
      case 'd': case 'i': {
        long v = va_arg(ap, long);
        if (v < 0) { put_char('-'); n++; v = -v; if (width) width--; }
        n += put_uint((unsigned long)v, 10, 0, width, pad);
        break;
      }
      case 'u': n += put_uint(va_arg(ap, unsigned long), 10, 0, width, pad); break;
      case 'x': n += put_uint(va_arg(ap, unsigned long), 16, 0, width, pad); break;
      case 'X': n += put_uint(va_arg(ap, unsigned long), 16, 1, width, pad); break;
      case 's': n += put_str(va_arg(ap, const char *)); break;
      case 'c': put_char((char)va_arg(ap, int)); n++; break;
      case '%': put_char('%'); n++; break;
      case '\0': fmt--; break;
      default: put_char('%'); put_char(*fmt); n += 2; break;
    }
  }
  va_end(ap);
  return n;
}

/* ------------------------------------------------------------------------ */
/* GCC may call these for structure copies and clears (built -nostdlib) */

void *memset(void *d, int c, ee_size_t n) {
  unsigned char *p = d;
  while (n--) *p++ = (unsigned char)c;
  return d;
}

void *memcpy(void *d, const void *s, ee_size_t n) {
  unsigned char *p = d;
  const unsigned char *q = s;
  while (n--) *p++ = *q++;
  return d;
}
