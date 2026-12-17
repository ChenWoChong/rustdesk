#import "media.h"
#import <AppKit/AppKit.h>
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
    ssize_t r = out ? send(fd, p, n, 0) : recv(fd, p, n, MSG_WAITALL);
    if (r <= 0)
      exit(4);
    p += r;
    n -= r;
  }
}
static int connectPeer(char **argv) {
  alarm(12);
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
  struct timeval limit = {5, 0};
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
  // Prove possession of this run's SSH-delivered secret before capture.
  unsigned char proof[crypto_auth_BYTES];
  const unsigned char *mode = (const unsigned char *)argv[4];
  if (!tx && crypto_auth(proof, mode, strlen(argv[4]), key))
    return 7;
  io(!tx, proof, sizeof proof);
  if (tx && crypto_auth_verify(proof, mode, strlen(argv[4]), key))
    return 8;
  alarm(90);
  return 0;
}

// The two planes are in a 2:1 ratio. Every stripe covers whole rows and
// belongs to one plane. Row padding on a capture surface never goes on wire.
static void transfer(CVPixelBufferRef frame, int w, int h, int parts,
                     uint64_t sequence, unsigned char *cipher) {
  if (CVPixelBufferGetWidth(frame) != (size_t)w ||
      CVPixelBufferGetHeight(frame) != (size_t)h ||
      CVPixelBufferGetPixelFormatType(frame) !=
          kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
      CVPixelBufferGetPlaneCount(frame) != 2 ||
      CVPixelBufferLockBaseAddress(frame, tx ? kCVPixelBufferLock_ReadOnly : 0))
    exit(6);
  int rows = h * 3 / 2 / parts, len = rows * w,
      packet = len + crypto_secretbox_MACBYTES;
  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  dispatch_group_t group = dispatch_group_create();
  dispatch_semaphore_t ready[6];
  for (int j = 0; j < parts; j++) {
    int plane = j * rows >= h;
    size_t stride = CVPixelBufferGetBytesPerRowOfPlane(frame, plane);
    size_t first = j * rows - plane * h;
    unsigned char *base = CVPixelBufferGetBaseAddressOfPlane(frame, plane);
    if (!base || stride < (size_t)w ||
        first + rows > CVPixelBufferGetHeightOfPlane(frame, plane))
      exit(6);
    unsigned char *pixels = base + first * stride;
    unsigned char *buf = cipher + j * packet;
    if (!tx)
      io(0, buf, packet);
    dispatch_semaphore_t gate = ready[j] = dispatch_semaphore_create(0);
    dispatch_group_async(group, q, ^{
      unsigned char nonce[crypto_secretbox_NONCEBYTES] = {0};
      uint64_t id = sequence * 8 + j;
      memcpy(nonce, &id, sizeof id);
      unsigned char *data = stride == (size_t)w ? pixels : malloc(len);
      if (!data)
        exit(6);
      if (tx) {
        if (data != pixels)
          for (int r = 0; r < rows; r++)
            memcpy(data + w * r, pixels + stride * r, w);
        if (crypto_secretbox_easy(buf, data, len, nonce, key))
          exit(7);
        dispatch_semaphore_signal(gate);
      } else {
        if (crypto_secretbox_open_easy(data, buf, packet, nonce, key))
          exit(8);
        if (data != pixels)
          for (int r = 0; r < rows; r++)
            memcpy(pixels + stride * r, data + w * r, w);
      }
      if (data != pixels)
        free(data);
    });
  }
  if (tx)
    for (int j = 0; j < parts; j++) {
      dispatch_semaphore_wait(ready[j], DISPATCH_TIME_FOREVER);
      io(1, cipher + j * packet, packet);
    }
  dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
  CVPixelBufferUnlockBaseAddress(frame, tx ? kCVPixelBufferLock_ReadOnly : 0);
}

static CVPixelBufferPoolRef poolFor(int w, int h) {
  NSDictionary *attrs = @{
    (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    (id)kCVPixelBufferWidthKey : @(w),
    (id)kCVPixelBufferHeightKey : @(h),
    (id)kCVPixelBufferPixelFormatTypeKey :
        @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
  };
  CVPixelBufferPoolRef pool = NULL;
  if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs,
                              &pool))
    exit(5);
  return pool;
}

static void pattern(CVPixelBufferRef frame, int w, int h, int i, BOOL verify) {
  if (CVPixelBufferLockBaseAddress(frame, 0))
    exit(6);
  size_t stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0);
  unsigned char *y = CVPixelBufferGetBaseAddressOfPlane(frame, 0);
  unsigned char *uv = CVPixelBufferGetBaseAddressOfPlane(frame, 1);
  size_t chroma = CVPixelBufferGetBytesPerRowOfPlane(frame, 1);
  if (verify) {
    if (memcmp(y, &i, sizeof i) || uv[chroma * (h / 2 - 1) + w - 1] != 128 ||
        y[stride * (h - 1) + w - 1] != 200)
      exit(9);
  } else {
    memset(uv, 128, chroma * h / 2);
    memset(y, 200, stride * h);
    memcpy(y, &i, sizeof i);
    for (int row = h / 3; row < h * 2 / 3; row++)
      memset(y + row * stride + (i * 12) % (w - w / 6), 40, w / 6);
  }
  CVPixelBufferUnlockBaseAddress(frame, 0);
}

static void run(BOOL live, BOOL resize, int parts) {
  unsigned char *cipher = malloc(SIZE + 6 * crypto_secretbox_MACBYTES);
  if (!cipher)
    exit(5);
  CVPixelBufferPoolRef pool = NULL;
  int width = 0;
  int count = resize ? 360 : N;
  double start = now(), lat[N];
  int late = 0, changes = 0;
  for (int i = 0; i < count; i++)
    @autoreleasepool {
      int w = (resize && (i / 90) % 2) ? 1920 : W, h = w * 9 / 16;
      if (w != width) {
        if (pool)
          CVPixelBufferPoolRelease(pool);
        if (!tx || !live)
          pool = poolFor(w, h);
        if (tx && i > 0) {
          usleep(320000);
          changes++;
        }
        width = w;
      }
      CVPixelBufferRef frame = NULL;
      if (tx && live) {
        double deadline = now() + 4000;
        while (!(frame = copyLatestFrame())) {
          if (now() > deadline) {
            fprintf(stderr, "No new screen frame for 4 seconds. Run with "
                            "moving content.\n");
            exit(12);
          }
          usleep(500);
        }
        if (i == 0)
          start = now();
      } else {
        if (CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &frame))
          exit(5);
        if (tx) {
          double left = start + i * 1000.0 / 60 + changes * 320 - now();
          if (left > 0)
            usleep(left * 1000);
          pattern(frame, w, h, i, NO);
        }
      }
      double t = now();
      transfer(frame, w, h, parts, (uint64_t)parts * N + i, cipher);
      if (!tx && !live)
        pattern(frame, w, h, i, YES);
      // The sender can start the next frame while AppKit schedules this one.
      unsigned char ack = 0;
      io(!tx, &ack, 1);
      if (!tx)
        present(frame);
      CVPixelBufferRelease(frame);
      lat[i] = now() - t;
      if (lat[i] > 1000.0 / 60)
        late++;
    }
  double dt = now() - start;
  qsort(lat, count, sizeof(double), cmp);
  printf("%s stripes=%d frames=%d fps=%.2f", tx ? "tx" : "rx", parts, count,
         count * 1000 / dt);
  if (tx)
    printf(" ack_ms=%.2f ack95=%.2f over16.67=%d", lat[count / 2],
           lat[count * 95 / 100], late);
  puts("");
  fflush(stdout);
  free(cipher);
  if (pool)
    CVPixelBufferPoolRelease(pool);
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc == 2 && !strcmp(argv[1], "permission")) {
      [NSApplication sharedApplication];
      BOOL ok =
          CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess();
      fprintf(stderr, "capture permission: %d\n", ok);
      return ok ? 0 : 11;
    }
    if (argc != 5 || (strcmp(argv[1], "send") && strcmp(argv[1], "receive")))
      return 1;
    BOOL live = !strcmp(argv[4], "live"), resize = !strcmp(argv[4], "resize");
    BOOL bench = !strcmp(argv[4], "bench");
    if (!live && !resize && !bench && strcmp(argv[4], "display"))
      return 1;
    int rc = connectPeer(argv);
    if (rc)
      return rc;
    if (live || (!bench && !tx)) {
      [NSApplication sharedApplication];
      if (!tx)
        startViewer();
      if (tx && live)
        startCapture();
      runWindow(^{
        run(live, resize, 6);
      });
    } else {
      if (bench)
        run(NO, NO, 3);
      run(NO, resize, 6);
    }
    sodium_memzero(key, sizeof key);
    close(fd);
  }
}
