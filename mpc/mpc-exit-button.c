/*
 * mpc-exit-button: an exit control for ScummVM on standalone MPCs of both generations.
 *
 * Watches the MPC's own buttons (its internal USB MIDI control surface) and, when STOP is held
 * for HOLD_MS, sends SIGTERM to ScummVM. SDL turns that into a quit event; with
 * gui_return_to_launcher_at_exit=true ScummVM goes back to its launcher instead of quitting.
 * Held in the launcher, ScummVM quits and the MPC software restarts.
 * A short tap sends SIGUSR1, which our patched ScummVM turns into its main menu (pause, save, load).
 * If STOP is still held after KILL_MS, ScummVM is force-killed (for a hung game).
 *
 * Usage: mpc-exit-button <scummvm pid> [note, default 0x51 = STOP] [hold ms, default 1000]
 *
 * Reads the buttons through the ALSA sequencer (shared, so other listeners don't block it),
 * falling back to /dev/snd/midiC0D0. Logs the first notes it sees, so a different button can be
 * picked by its note number. Exits when ScummVM exits.
 *
 * Freestanding (no libc), like kmstest. Build:
 *   clang --target=aarch64-linux-gnu -O2 -ffreestanding -nostdlib -static \
 *         -fno-stack-protector -fuse-ld=lld -o mpc-exit-button mpc-exit-button.c
 * or natively on 64-bit ARM:
 *   gcc -O2 -ffreestanding -nostdlib -static -no-pie -fno-stack-protector -o mpc-exit-button mpc-exit-button.c
 * 32-bit ARM (first-generation MPCs): the same, with -marm -mcpu=cortex-a17.
 */

typedef unsigned char u8;
typedef unsigned int u32;
typedef long i64;   /* the size of a register: 32 bits on first-generation MPCs */
typedef unsigned long uword;

#if defined(__aarch64__)
enum { SYS_openat = 56, SYS_close = 57, SYS_read = 63, SYS_write = 64, SYS_ioctl = 29,
       SYS_ppoll = 73, SYS_kill = 129, SYS_clock_gettime = 113, SYS_exit_group = 94 };
static i64 sc6(i64 n, i64 a, i64 b, i64 c, i64 d, i64 e, i64 f) {
  register i64 x8 __asm__("x8") = n;
  register i64 x0 __asm__("x0") = a; register i64 x1 __asm__("x1") = b;
  register i64 x2 __asm__("x2") = c; register i64 x3 __asm__("x3") = d;
  register i64 x4 __asm__("x4") = e; register i64 x5 __asm__("x5") = f;
  __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
  return x0;
}
#elif defined(__arm__)
/* clock_gettime64 and ppoll_time64: the ones with 64-bit times, as in struct timespec64 below */
enum { SYS_openat = 322, SYS_close = 6, SYS_read = 3, SYS_write = 4, SYS_ioctl = 54,
       SYS_ppoll = 414, SYS_kill = 37, SYS_clock_gettime = 403, SYS_exit_group = 248 };
static i64 sc6(i64 n, i64 a, i64 b, i64 c, i64 d, i64 e, i64 f) {
  register i64 r7 __asm__("r7") = n;
  register i64 r0 __asm__("r0") = a; register i64 r1 __asm__("r1") = b;
  register i64 r2 __asm__("r2") = c; register i64 r3 __asm__("r3") = d;
  register i64 r4 __asm__("r4") = e; register i64 r5 __asm__("r5") = f;
  __asm__ volatile("svc 0" : "+r"(r0) : "r"(r7), "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5) : "memory");
  return r0;
}
#elif defined(__x86_64__)   /* only for testing off-device */
enum { SYS_openat = 257, SYS_close = 3, SYS_read = 0, SYS_write = 1, SYS_ioctl = 16,
       SYS_ppoll = 271, SYS_kill = 62, SYS_clock_gettime = 228, SYS_exit_group = 231 };
static i64 sc6(i64 n, i64 a, i64 b, i64 c, i64 d, i64 e, i64 f) {
  i64 r;
  register i64 r10 __asm__("r10") = d; register i64 r8 __asm__("r8") = e; register i64 r9 __asm__("r9") = f;
  __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
  return r;
}
#else
#error unsupported architecture
#endif

#define AT_FDCWD (-100)
#define O_RDONLY 0
#define O_RDWR 02
#define O_NONBLOCK 04000
#define O_CLOEXEC 02000000
#define POLLIN 1
#define SIGKILL 9
#define SIGUSR1 10
#define SIGTERM 15
#define ESRCH 3
#define EINTR 4
#define EAGAIN 11

/* Linux ioctl numbers (asm-generic layout, same on arm64 and x86_64) */
#define IOC(dir, type, nr, size) (((u32)(dir) << 30) | ((u32)(size) << 16) | ((u32)(type) << 8) | (u32)(nr))
#define IOR(t, n, s) IOC(2, t, n, sizeof(s))
#define IOW(t, n, s) IOC(1, t, n, sizeof(s))
#define IOWR(t, n, s) IOC(3, t, n, sizeof(s))

/* ------------------------------------------------- ALSA sequencer (from <sound/asequencer.h>) */
struct seq_addr { u8 client, port; };
struct seq_client_info {
  int client; int type; char name[64]; u32 filter; u8 multicast_filter[8]; u8 event_filter[32];
  int num_ports; int event_lost; int card; int pid; u32 midi_version; u32 group_filter; char reserved[48];
};
struct seq_port_info {
  struct seq_addr addr; char name[64]; u32 capability; u32 type;
  int midi_channels, midi_voices, synth_voices, read_use, write_use;
  void *kernel; u32 flags; u8 time_queue, direction, ump_group; char reserved[57];
};
struct seq_port_subscribe {
  struct seq_addr sender, dest; u32 voices, flags; u8 queue; u8 pad[3]; char reserved[64];
};
struct seq_event {             /* 28 bytes */
  u8 type, flags; char tag; u8 queue; u32 time[2];
  struct seq_addr source, dest;
  union { struct { u8 channel, note, velocity, off_velocity; u32 duration; } note;
          struct { u32 len; void *ptr; } __attribute__((packed)) ext;
          u8 raw[12]; } data;
};
_Static_assert(sizeof(struct seq_event) == 28, "seq_event size");
_Static_assert(sizeof(struct seq_client_info) == 188, "client_info size");
_Static_assert(sizeof(struct seq_port_info) == (sizeof(void *) == 8 ? 168 : 164), "port_info size");
_Static_assert(sizeof(struct seq_port_subscribe) == 80, "subscribe size");

#define SEQ_IOCTL_CLIENT_ID IOR('S', 0x01, int)
#define SEQ_IOCTL_SET_CLIENT_INFO IOW('S', 0x11, struct seq_client_info)
#define SEQ_IOCTL_CREATE_PORT IOWR('S', 0x20, struct seq_port_info)
#define SEQ_IOCTL_SUBSCRIBE_PORT IOW('S', 0x30, struct seq_port_subscribe)
#define SEQ_IOCTL_QUERY_NEXT_CLIENT IOWR('S', 0x51, struct seq_client_info)
#define SEQ_IOCTL_QUERY_NEXT_PORT IOWR('S', 0x52, struct seq_port_info)
#define CAP_READ (1u << 0)
#define CAP_WRITE (1u << 1)
#define CAP_SUBS_READ (1u << 5)
#define CAP_SUBS_WRITE (1u << 6)
#define CAP_NO_EXPORT (1u << 7)
#define PORT_TYPE_MIDI_GENERIC (1u << 1)
#define PORT_TYPE_APPLICATION (1u << 20)
#define EV_NOTEON 6
#define EV_NOTEOFF 7
#define EV_LENGTH_MASK (3 << 2)
#define EV_LENGTH_VARIABLE (1 << 2)
#define EXT_MASK 0xc0000000u

/* ------------------------------------------------------------------ helpers */
static void out(const char *s) { i64 n = 0; while (s[n]) n++; sc6(SYS_write, 2, (i64)s, n, 0, 0, 0); }
static void outnum(i64 v) {
  char b[24]; int i = 23; b[i] = 0; int neg = v < 0; uword u = neg ? -(uword)v : (uword)v;
  do { b[--i] = '0' + u % 10; u /= 10; } while (u);
  if (neg) b[--i] = '-';
  out(b + i);
}
static void outhex(u32 v) { char b[5] = "0x00"; const char *h = "0123456789ABCDEF"; b[2] = h[(v >> 4) & 15]; b[3] = h[v & 15]; out(b); }
/* Compilers may emit calls to these even when freestanding. */
__attribute__((used)) void *memset(void *d, int c, unsigned long n) { volatile u8 *p = d; while (n--) *p++ = (u8)c; return d; }
__attribute__((used)) void *memcpy(void *d, const void *s, unsigned long n) { volatile u8 *a = d; const u8 *b = s; while (n--) *a++ = *b++; return d; }
static void zero(void *p, i64 n) { memset(p, 0, (unsigned long)n); }
static int contains(const char *s, const char *w) {
  for (; *s; s++) { const char *a = s, *b = w; while (*a && *b && *a == *b) { a++; b++; } if (!*b) return 1; }
  return 0;
}
static i64 parse(const char *s) {   /* decimal or 0x-hex */
  i64 v = 0; int base = 10;
  if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) { base = 16; s += 2; }
  for (; *s; s++) {
    int d = (*s >= '0' && *s <= '9') ? *s - '0' : (*s >= 'a' && *s <= 'f') ? *s - 'a' + 10 :
            (*s >= 'A' && *s <= 'F') ? *s - 'A' + 10 : 99;
    if (d >= base) return -1;
    v = v * base + d;
  }
  return v;
}
struct timespec64 { long long sec, nsec; };
static long long now_ms(void) { struct timespec64 t; sc6(SYS_clock_gettime, 1 /* MONOTONIC */, (i64)&t, 0, 0, 0, 0); return t.sec * 1000 + (i64)t.nsec / 1000000; }
static void finish(int code) { sc6(SYS_exit_group, code, 0, 0, 0, 0, 0); for (;;) {} }

/* ------------------------------------------------------------------ state */
static i64 target, exit_note = 0x51, hold_ms = 1000;
static const i64 kill_ms = 6000;
static int held, sent_term, sent_kill, logged;
static long long pressed_at;

static void on_note(int channel, int note, int velocity) {
  if (logged < 60) {
    logged++;
    out(velocity ? "press   " : "release "); out("ch "); outnum(channel + 1); out(" note "); outhex(note);
    out("\n");
  }
  if (channel != 0 || note != exit_note) return;
  if (velocity && !held) { held = 1; sent_term = sent_kill = 0; pressed_at = now_ms(); }
  else if (!velocity && held) {
    held = 0;
    if (!sent_term && now_ms() - pressed_at < hold_ms) {
      out("exit button tapped: asking ScummVM for its main menu\n");
      sc6(SYS_kill, target, SIGUSR1, 0, 0, 0, 0);
    }
  }
}

static void check_hold(void) {
  if (!held) return;
  long long t = now_ms() - pressed_at;
  if (!sent_term && t >= hold_ms) {
    sent_term = 1;
    out("exit button held: asking ScummVM to leave (back to launcher, or quit from the launcher)\n");
    sc6(SYS_kill, target, SIGTERM, 0, 0, 0, 0);
  }
  if (!sent_kill && t >= kill_ms) {
    sent_kill = 1;
    out("exit button still held: force-quitting ScummVM\n");
    sc6(SYS_kill, target, SIGKILL, 0, 0, 0, 0);
  }
}

/* ------------------------------------------------------------------ sources */
static int open_seq(void) {
  i64 fd = sc6(SYS_openat, AT_FDCWD, (i64)"/dev/snd/seq", O_RDWR | O_NONBLOCK | O_CLOEXEC, 0, 0, 0);
  if (fd < 0) { out("sequencer: cannot open /dev/snd/seq ("); outnum(-fd); out(")\n"); return -1; }
  int me = -1;
  if (sc6(SYS_ioctl, fd, SEQ_IOCTL_CLIENT_ID, (i64)&me, 0, 0, 0) < 0 || me < 0) { out("sequencer: no client id\n"); goto fail; }

  struct seq_client_info ci; zero(&ci, sizeof ci);
  ci.client = me; ci.type = 1; /* user client */
  const char *nm = "mpc-exit-button"; for (int i = 0; nm[i]; i++) ci.name[i] = nm[i];
  sc6(SYS_ioctl, fd, SEQ_IOCTL_SET_CLIENT_INFO, (i64)&ci, 0, 0, 0);   /* cosmetic */

  struct seq_port_info pi; zero(&pi, sizeof pi);
  pi.addr.client = (u8)me;
  for (int i = 0; nm[i]; i++) pi.name[i] = nm[i];
  pi.capability = CAP_WRITE | CAP_SUBS_WRITE;
  pi.type = PORT_TYPE_MIDI_GENERIC | PORT_TYPE_APPLICATION;
  pi.midi_channels = 16;
  if (sc6(SYS_ioctl, fd, SEQ_IOCTL_CREATE_PORT, (i64)&pi, 0, 0, 0) < 0) { out("sequencer: cannot create port\n"); goto fail; }
  u8 myport = pi.addr.port;

  int connected = 0;
  zero(&ci, sizeof ci); ci.client = -1;
  while (sc6(SYS_ioctl, fd, SEQ_IOCTL_QUERY_NEXT_CLIENT, (i64)&ci, 0, 0, 0) >= 0) {
    ci.name[63] = 0;
    /* Hardware clients only (card >= 0); skip the USB gadget (MIDI from a computer). */
    if (ci.client != me && ci.card >= 0 && !contains(ci.name, "Gadget")) {
      struct seq_port_info p; zero(&p, sizeof p);
      p.addr.client = (u8)ci.client; p.addr.port = 255;   /* kernel adds 1 -> starts at 0 */
      while (sc6(SYS_ioctl, fd, SEQ_IOCTL_QUERY_NEXT_PORT, (i64)&p, 0, 0, 0) >= 0) {
        p.name[63] = 0;
        if ((p.capability & (CAP_READ | CAP_SUBS_READ)) == (CAP_READ | CAP_SUBS_READ) && !(p.capability & CAP_NO_EXPORT)) {
          struct seq_port_subscribe s; zero(&s, sizeof s);
          s.sender = p.addr; s.dest.client = (u8)me; s.dest.port = myport;
          i64 r = sc6(SYS_ioctl, fd, SEQ_IOCTL_SUBSCRIBE_PORT, (i64)&s, 0, 0, 0);
          out("sequencer: "); out(r >= 0 ? "listening to " : "could not listen to ");
          out(ci.name); out(" / "); out(p.name); out(" ("); outnum(p.addr.client); out(":"); outnum(p.addr.port); out(")\n");
          if (r >= 0) connected++;
        }
      }
    }
  }
  if (!connected) { out("sequencer: found no MPC control-surface port\n"); goto fail; }
  return (int)fd;
fail:
  sc6(SYS_close, fd, 0, 0, 0, 0, 0);
  return -1;
}

static void read_seq(int fd) {
  static u8 buf[4096];
  for (;;) {
    i64 n = sc6(SYS_read, fd, (i64)buf, sizeof buf, 0, 0, 0);
    if (n <= 0) return;
    i64 off = 0;
    while (off + (i64)sizeof(struct seq_event) <= n) {
      struct seq_event *e = (struct seq_event *)(buf + off);
      off += sizeof(struct seq_event);
      if ((e->flags & EV_LENGTH_MASK) == EV_LENGTH_VARIABLE) off += e->data.ext.len & ~EXT_MASK;
      if (e->type == EV_NOTEON) on_note(e->data.note.channel & 15, e->data.note.note & 127, e->data.note.velocity);
      else if (e->type == EV_NOTEOFF) on_note(e->data.note.channel & 15, e->data.note.note & 127, 0);
    }
  }
}

static int open_raw(void) {
  i64 fd = sc6(SYS_openat, AT_FDCWD, (i64)"/dev/snd/midiC0D0", O_RDONLY | O_NONBLOCK | O_CLOEXEC, 0, 0, 0);
  if (fd < 0) { out("raw MIDI: cannot open /dev/snd/midiC0D0 ("); outnum(-fd); out(")\n"); return -1; }
  out("raw MIDI: listening to /dev/snd/midiC0D0\n");
  return (int)fd;
}

static void read_raw(int fd) {
  static int status, have, d1, in_sysex;
  u8 buf[256];
  for (;;) {
    i64 n = sc6(SYS_read, fd, (i64)buf, sizeof buf, 0, 0, 0);
    if (n <= 0) return;
    for (i64 i = 0; i < n; i++) {
      u8 b = buf[i];
      if (b >= 0xF8) continue;                          /* real-time bytes */
      if (b == 0xF0) { in_sysex = 1; continue; }
      if (b == 0xF7) { in_sysex = 0; continue; }
      if (b & 0x80) { in_sysex = 0; status = (b < 0xF0) ? b : 0; have = 0; continue; }
      if (in_sysex || !status) continue;
      int kind = status & 0xF0;
      if (kind == 0xC0 || kind == 0xD0) continue;      /* one data byte: ignore */
      if (!have) { d1 = b; have = 1; continue; }
      have = 0;                                         /* running status: keep status */
      if (kind == 0x90) on_note(status & 15, d1, b);
      else if (kind == 0x80) on_note(status & 15, d1, 0);
    }
  }
}

/* ------------------------------------------------------------------ main */
struct pollfd { int fd; short events, revents; };

__attribute__((used)) void cstart(i64 *sp) {
  int argc = (int)sp[0]; char **argv = (char **)(sp + 1);
  if (argc < 2 || (target = parse(argv[1])) <= 0) { out("usage: mpc-exit-button <pid> [note] [hold_ms]\n"); finish(2); }
  if (argc > 2) { i64 v = parse(argv[2]); if (v >= 0 && v < 128) exit_note = v; }
  if (argc > 3) { i64 v = parse(argv[3]); if (v >= 100 && v < 60000) hold_ms = v; }
  out("mpc-exit-button: hold note "); outhex((u32)exit_note); out(" (ch 1) for "); outnum(hold_ms);
  out(" ms to leave the game, tap it for the menu; ScummVM pid "); outnum(target); out("\n");

  int raw = 0, fd = open_seq();
  if (fd < 0) { fd = open_raw(); raw = 1; }
  if (fd < 0) out("no button input available: use ScummVM's own menus to quit\n");

  for (;;) {
    i64 r = sc6(SYS_kill, target, 0, 0, 0, 0, 0);
    if (r == -ESRCH) { out("ScummVM has exited\n"); finish(0); }
    struct timespec64 to = { 0, 50 * 1000000 };
    if (fd >= 0) {
      struct pollfd p = { fd, POLLIN, 0 };
      i64 pr = sc6(SYS_ppoll, (i64)&p, 1, (i64)&to, 0, 8, 0);
      if (pr > 0 && (p.revents & POLLIN)) { if (raw) read_raw(fd); else read_seq(fd); }
      else if (pr > 0 && p.revents) { out("button input closed\n"); sc6(SYS_close, fd, 0, 0, 0, 0, 0); fd = -1; held = 0; }
    } else {
      sc6(SYS_ppoll, 0, 0, (i64)&to, 0, 8, 0);
    }
    check_hold();
  }
}

#if defined(__aarch64__)
__asm__(".global _start\n_start:\n mov x29, #0\n mov x30, #0\n mov x0, sp\n and sp, x0, #-16\n bl cstart\n");
#elif defined(__arm__)
__asm__(".arm\n.global _start\n.type _start,%function\n_start:\n mov fp, #0\n mov lr, #0\n mov r0, sp\n bic r1, sp, #7\n mov sp, r1\n bl cstart\n");
#else
__asm__(".global _start\n_start:\n xor %rbp, %rbp\n mov %rsp, %rdi\n and $-16, %rsp\n call cstart\n hlt\n");
#endif
