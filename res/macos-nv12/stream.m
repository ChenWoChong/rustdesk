#include <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <netinet/tcp.h>
#include <sodium.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#define W 3840
#define H 2160
#define L (W * H)
#define SIZE (L + L / 2)
#define N 600
static int tx, fd;
static unsigned char key[crypto_secretbox_KEYBYTES];
double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
int cmp(const void *l, const void *r) {
  double d = *(const double *)l - *(const double *)r;
  return (d > 0) - (d < 0);
}
void io(int out, unsigned char *p, int n) {
  while (n > 0) {
    ssize_t r = out ? send(fd, p, n, 0) : recv(fd, p, n, 0);
    if (r <= 0)
      exit(4);
    p += r;
    n -= r;
  }
}
int main(int argc, char **argv) {
  if (argc != 4 || (strcmp(argv[1], "send") && strcmp(argv[1], "receive")))
    return 1;
  alarm(90);
  tx = !strcmp(argv[1], "send");
  if (sodium_init() < 0 || fread(key, 1, sizeof key, stdin) != sizeof key)
    return 1;
  fd = socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  struct sockaddr_in dst = {.sin_family = AF_INET,
                            .sin_port = htons(45921),
                            .sin_addr = {inet_addr(argv[2])}},
                     src = {.sin_family = AF_INET,
                            .sin_addr = {inet_addr(argv[3])}};
  if (dst.sin_addr.s_addr == INADDR_NONE ||
      src.sin_addr.s_addr == INADDR_NONE || !dst.sin_addr.s_addr ||
      !src.sin_addr.s_addr)
    return 2;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  if (bind(fd, (void *)(tx ? &src : &dst), sizeof(dst)))
    return 2;
  if (tx) {
    usleep(400000);
    if (connect(fd, (void *)&dst, sizeof(dst)))
      return 3;
  } else {
    socklen_t n = sizeof(src);
    listen(fd, 1);
    int c = accept(fd, (void *)&src, &n);
    close(fd);
    fd = c;
    if (c < 0 || src.sin_addr.s_addr != inet_addr(argv[3]))
      return 3;
  }
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  CFDictionaryRef opts = (__bridge CFDictionaryRef)
      @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
  CVPixelBufferRef pixel;
  if (CVPixelBufferCreate(NULL, W, H,
                          kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, opts,
                          &pixel) != 0)
    return 5;
  for (int i = 0; i < 2; i++)
    if (CVPixelBufferGetBytesPerRowOfPlane(pixel, i) != W)
      return 6;
  unsigned char *plain = malloc(SIZE), *cipher = malloc(SIZE + 192);
  for (int i = 0; i < SIZE; i++)
    plain[i] = (i < L ? 16 + (i / 32 + i / W * 53) % 219 : 128);
  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  for (int mode = 1; mode < 3; mode++) {
    int parts = (int[]){1, 3, 6}[mode], len = SIZE / parts;
    dispatch_group_t group = dispatch_group_create();
    dispatch_semaphore_t ready[6];
    for (int j = 0; j < parts; j++)
      ready[j] = dispatch_semaphore_create(0);
    double start = now(), lat[N], work[N];
    int late = 0;
    for (int i = 0; i < N; i++) {
      double left = start + i * 1000.0 / 60 - now();
      if (tx && left > 0)
        usleep(left * 1000);
      unsigned char ack = 0;
      double t = now();
      if (tx) {
        memcpy(plain, &i, 4);
        memset(plain + W * ((i + 1) % H), i % 220 + 16, W);
      }
      double b = now();
      if (!tx)
        CVPixelBufferLockBaseAddress(pixel, 0);
      unsigned char *y = tx ? 0 : CVPixelBufferGetBaseAddressOfPlane(pixel, 0),
                    *uv = tx ? 0 : CVPixelBufferGetBaseAddressOfPlane(pixel, 1);
      for (int j = 0; j < parts; j++) {
        if (!tx)
          io(0, cipher + j * (len + 16), len + 16);
        dispatch_semaphore_t gate = ready[j];
        dispatch_group_async(group, q, ^{
          unsigned char nonce[24] = {0};
          unsigned long long id = ((unsigned long long)mode * N + i) * 8 + j;
          memcpy(nonce, &id, 8);
          unsigned char *buf = cipher + j * (len + 16);
          int off = j * len;
          if (tx) {
            if (crypto_secretbox_easy(buf, plain + off, len, nonce, key))
              exit(7);
          } else {
            unsigned char *out = (off < L ? y + off : uv + (off - L));
            if (crypto_secretbox_open_easy(out, buf, len + 16, nonce, key))
              exit(8);
          }
          if (tx)
            dispatch_semaphore_signal(gate);
        });
      }
      if (tx)
        for (int j = 0; j < parts; j++) {
          dispatch_semaphore_wait(ready[j], DISPATCH_TIME_FOREVER);
          io(1, cipher + j * (len + 16), len + 16);
        }
      dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
      if (!tx) {
        if (memcmp(y, &i, 4) || uv[L / 2 - 1] != 128 ||
            y[W * ((i + 1) % H)] != i % 220 + 16)
          exit(9);
        CVPixelBufferUnlockBaseAddress(pixel, 0);
      }
      work[i] = now() - b;
      io(!tx, &ack, 1);
      lat[i] = now() - t;
      if (lat[i] > 1000.0 / 60)
        late++;
    }
    double dt = now() - start;
    qsort(work, N, sizeof(double), cmp);
    qsort(lat, N, sizeof(double), cmp);
    printf("%s stripes=%d frames=%d fps=%.2f pipeline_ms=%.2f p95=%.2f",
           tx ? "tx" : "rx", parts, N, N * 1000 / dt, work[N / 2],
           work[N * 95 / 100]);
    if (tx)
      printf(" ack_ms=%.2f ack95=%.2f over16.67=%d", lat[N / 2],
             lat[N * 95 / 100], late);
    puts("");
    fflush(stdout);
  }
  sodium_memzero(key, sizeof key);
  close(fd);
}
