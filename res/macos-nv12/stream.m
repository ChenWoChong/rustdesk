#import "media.h"
#import "wire.h"
#import <AppKit/AppKit.h>
#include <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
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

static void captureFrames(RDWire *wire, int w, int h, bool rgb, bool session) {
  VTPixelTransferSessionRef convert = NULL;
  CVPixelBufferPoolRef pool = NULL;
  if (rgb) {
    if (VTPixelTransferSessionCreate(NULL, &convert))
      exit(12);
    pool = poolFor(w, h);
  }
  CVPixelBufferRef pending = NULL;
  double last = now(), start = 0;
  unsigned frames = 0;
  while (session || frames < 600)
    @autoreleasepool {
      double timeout = (pending ? 150 : 1000) - (now() - last);
      CVPixelBufferRef source = copyLatestFrame(timeout);
      if (!source) {
        double idle = now() - last;
        if (pending && idle >= 150) {
          if (rd_write_frame(wire, pending, RD_RGB))
            exit(4);
          CVPixelBufferRelease(pending);
          pending = NULL;
        } else if (idle >= 1000) {
          if (rd_write_frame(wire, NULL, RD_IDLE))
            exit(4);
          last = now();
        }
        continue;
      }
      last = now();
      if (!frames)
        start = last;
      CVPixelBufferRef output = source;
      if (rgb) {
        if (pending)
          CVPixelBufferRelease(pending);
        pending = source;
        if (CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &output) ||
            VTPixelTransferSessionTransferImage(convert, source, output))
          exit(12);
      }
      if (rd_write_frame(wire, output, RD_VIDEO))
        exit(4);
      CVPixelBufferRelease(output);
      frames++;
    }
  if (rd_drain(wire))
    exit(4);
  printf("tx width=%d frames=%u fps=%.2f\n", w, frames,
         frames * 1000 / (now() - start));
  fflush(stdout);
  if (pending)
    CVPixelBufferRelease(pending);
  if (pool)
    CVPixelBufferPoolRelease(pool);
  if (convert)
    CFRelease(convert);
}

// Exercise a full-colour snapshot, a single changed strip and a no-change
// snapshot. Check every pixel, including all strips reused by the receiver.
static void verifyRGB(RDWire *wire, int w, int h) {
  for (int i = 0; i < 3; i++) {
    CVPixelBufferRef f = NULL;
    if (tx) {
      if (CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA, NULL, &f))
        exit(5);
    } else {
      int kind = rd_read_frame(wire, &f);
      int expected = i == 0 ? RD_ALL : i == 1 ? 4 : 0;
      if (!f || kind != (RD_RGB | expected))
        exit(9);
    }
    if (CVPixelBufferLockBaseAddress(f, 0))
      exit(6);
    uint8_t *p = CVPixelBufferGetBaseAddress(f);
    for (int y = 0; y < h; y++) {
      uint8_t value = i && y / (h / RD_PARTS) == 2 ? 95 : 37;
      for (int x = 0; x < w * 4; x++) {
        if (tx)
          p[x] = value;
        else if (p[x] != value)
          exit(9);
      }
      p += CVPixelBufferGetBytesPerRow(f);
    }
    CVPixelBufferUnlockBaseAddress(f, 0);
    if (tx && rd_write_frame(wire, f, RD_RGB))
      exit(4);
    CVPixelBufferRelease(f);
  }
  if (tx && rd_drain(wire))
    exit(4);
  puts("RGB snapshot, changed strip and reuse verified");
}

static void run(NSString *mode, int width, bool live, bool session) {
  bool resize = [mode isEqual:@"resize"];
  bool verify = [mode isEqual:@"verify"];
  int count = resize ? 360 : 600;
#ifdef RD_DISPLAY_TEST
  double submitMS[600];
#endif
  double gaps[600], start = now(), previous = start;
  int slow = 0, stills = 0;
  RDWire *wire = NULL;
  CVPixelBufferPoolRef pool = NULL;
  uint8_t epochKey[32];
  int w = 0, h = 0;
  for (int i = 0; i < count; i++)
    @autoreleasepool {
      // A heartbeat can arrive before the first video frame. Keep its sequence.
      if (!wire || (resize && i > 0 && i % 90 == 0)) {
        if (wire) {
          if (tx && rd_drain(wire))
            exit(4);
          rd_wire_free(wire);
          if (pool)
            CVPixelBufferPoolRelease(pool);
          if (tx)
            usleep(320000);
        }
        w = resize && (i / 90) % 2 ? 3840 : width;
        h = w * 9 / 16;
        uint8_t epoch = i / 90;
        if (resize && crypto_generichash(epochKey, 32, &epoch, 1, key, 32))
          exit(7);
        wire = rd_wire_new(fd, resize ? epochKey : key, w, h);
        if (!wire)
          exit(5);
        if (verify) {
          verifyRGB(wire, w, h);
          rd_wire_free(wire);
          return;
        }
        if (tx && live) {
          captureFrames(wire, w, h, [mode hasSuffix:@"rgb"], session);
          rd_wire_free(wire);
          return;
        }
        if (tx)
          pool = poolFor(w, h);
      }
      CVPixelBufferRef frame = NULL;
      if (tx) {
        double left =
            start + i * 1000.0 / 60 + (resize ? i / 90 * 320 : 0) - now();
        if (left > 0)
          usleep(left * 1000);
        if (CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &frame))
          exit(5);
        pattern(frame, w, h, i, NO);
        if (rd_write_frame(wire, frame, RD_VIDEO))
          exit(4);
      } else {
        int kind = rd_read_frame(wire, &frame);
        if (kind < 0) {
          fprintf(stderr, "receive failed %d\n", kind);
          exit(8);
        }
        if (!frame) {
          i--;
          continue;
        }
        if (kind & RD_RGB)
          stills++;
        if (!live)
          pattern(frame, w, h, i, YES);
#ifdef RD_DISPLAY_TEST
        double before = now();
#endif
        present(frame);
#ifdef RD_DISPLAY_TEST
        submitMS[i] = now() - before;
#endif
        if (kind & RD_RGB) {
          CVPixelBufferRelease(frame);
          i--;
          continue;
        }
      }
      CVPixelBufferRelease(frame);
      double end = now();
      if (!i)
        start = end;
      else {
        gaps[i - 1] = end - previous;
        if (gaps[i - 1] > 33.34)
          slow++;
      }
      previous = end;
    }
  if (tx && rd_drain(wire))
    exit(4);
#ifdef RD_DISPLAY_TEST
  if (!tx && live) {
    qsort(submitMS, count, sizeof(double), cmp);
    fprintf(stderr, "submit_ms p50=%.3f p95=%.3f\n",
            submitMS[count / 2], submitMS[count * 95 / 100]);
  }
#endif
  qsort(gaps, count - 1, sizeof(double), cmp);
  printf(
      "%s width=%d frames=%d fps=%.2f gap95=%.2f max=%.2f over33=%d rgb=%d\n",
      tx ? "tx" : "rx", width, count, 1000 * (count - 1) / (previous - start),
      gaps[(count - 1) * 95 / 100], gaps[count - 2], slow, stills);
  fflush(stdout);
  if (pool)
    CVPixelBufferPoolRelease(pool);
  rd_wire_free(wire);
  sodium_memzero(epochKey, sizeof epochKey);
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
    NSString *mode = [NSString stringWithUTF8String:argv[4]];
    if (![@[
          @"bench", @"bench4", @"verify", @"resize", @"display", @"display4",
          @"live", @"live5", @"live5rgb", @"live4096", @"session5", @"session4",
          @"session4096", @"session5rgb", @"session4rgb", @"session4096rgb"
        ] containsObject:mode])
      return 1;
    bool session = [mode hasPrefix:@"session"];
    bool live = session || [mode hasPrefix:@"live"];
    int width = [mode containsString:@"4096"] ? 4096
                : ([mode isEqual:@"live"] || [mode hasSuffix:@"4"] ||
                   [mode hasSuffix:@"4rgb"])
                    ? 3840
                    : 5120;
    int rc = connectPeer(argv);
    if (rc)
      return rc;
    if (session) {
      if (!tx)
        return 1;
      alarm(0);
    }
    if (live ||
        (!tx && ([mode hasPrefix:@"display"] || [mode isEqual:@"resize"]))) {
      [NSApplication sharedApplication];
      if (tx)
        startCapture(width, width * 9 / 16, [mode hasSuffix:@"rgb"], session);
      else
        startViewer(width, width * 9 / 16);
      runWindow(^{
        run(mode, width, live, session);
      });
    } else
      run(mode, width, live, session);
    sodium_memzero(key, sizeof key);
    close(fd);
  }
}
