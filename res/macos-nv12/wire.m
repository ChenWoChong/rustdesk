#import "wire.h"
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <stdatomic.h>
#include <sys/socket.h>

// RustDesk already links these libsodium symbols through sodiumoxide.
#ifdef RD_RECEIVER
extern int crypto_secretbox_open_easy(unsigned char *, const unsigned char *,
                                      unsigned long long, const unsigned char *,
                                      const unsigned char *);
#else
#include <sodium.h>
#endif

struct RDWire {
  int fd, width, height;
  const uint8_t *key;
  uint64_t sequence;
  uint8_t *cipher;
  CVPixelBufferPoolRef nv12, rgb;
  CVPixelBufferRef reference;
};

static bool bytes(int fd, bool write, void *ptr, size_t len) {
  uint8_t *p = ptr;
  while (len) {
    ssize_t n = write ? send(fd, p, len, 0) : recv(fd, p, len, MSG_WAITALL);
    if (n < 0 && errno == EINTR)
      continue;
    if (n <= 0)
      return false;
    p += n;
    len -= n;
  }
  return true;
}

RDWire *rd_wire_new(int fd, const uint8_t *key, int width, int height) {
  if (!((width == 5120 && height == 2880) ||
        (width == 4096 && height == 2304) ||
        (width == 3840 && height == 2160) || (width == 1920 && height == 1080)))
    return NULL;
  RDWire *s = calloc(1, sizeof(*s));
  if (!s)
    return NULL;
  s->fd = fd;
  s->key = key;
  s->width = width;
  s->height = height;
  s->cipher = malloc(width * height * 4 + 16 * RD_PARTS);
  if (!s->cipher) {
    free(s);
    return NULL;
  }
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
  return s;
}

void rd_wire_free(RDWire *s) {
  if (!s)
    return;
  if (s->nv12)
    CVPixelBufferPoolRelease(s->nv12);
  if (s->rgb)
    CVPixelBufferPoolRelease(s->rgb);
  if (s->reference)
    CVPixelBufferRelease(s->reference);
  free(s->cipher);
  free(s);
}

static void nonceFor(uint8_t *nonce, uint64_t sequence, int strip) {
  uint64_t value = CFSwapInt64HostToBig(sequence * 16 + strip);
  memcpy(nonce, &value, sizeof value);
}

static CVPixelBufferRef allocateFrame(RDWire *s, bool rgb) {
  CVPixelBufferPoolRef *pool = rgb ? &s->rgb : &s->nv12;
  if (!*pool) {
    NSDictionary *attrs = @{
      (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
      (id)kCVPixelBufferMetalCompatibilityKey : @YES,
      (id)kCVPixelBufferWidthKey : @(s->width),
      (id)kCVPixelBufferHeightKey : @(s->height),
      (id)kCVPixelBufferPixelFormatTypeKey :
          @(rgb ? kCVPixelFormatType_32BGRA
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    };
    if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs,
                                pool))
      return NULL;
  }
  CVPixelBufferRef frame = NULL;
  if (CVPixelBufferPoolCreatePixelBuffer(NULL, *pool, &frame))
    return NULL;
  if (!rgb)
    CVBufferSetAttachment(frame, kCVImageBufferYCbCrMatrixKey,
                          kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
  return frame;
}

static uint8_t *pixels(CVPixelBufferRef frame, bool rgb, int j, size_t rows,
                       size_t pitch) {
  int plane = j >= 8;
  uint8_t *base = rgb ? CVPixelBufferGetBaseAddress(frame)
                      : CVPixelBufferGetBaseAddressOfPlane(frame, plane);
  size_t stride = rgb ? CVPixelBufferGetBytesPerRow(frame)
                      : CVPixelBufferGetBytesPerRowOfPlane(frame, plane);
  if (!base || stride != pitch)
    return NULL;
  return base + (rgb ? j : j - plane * 8) * rows * pitch;
}

static bool transfer(RDWire *s, CVPixelBufferRef frame, unsigned kind,
                     bool tx) {
  bool rgb = (kind & RD_RGB) != 0;
  size_t pitch = s->width * (rgb ? 4 : 1);
  size_t rows = s->height / (rgb ? RD_PARTS : 8);
  size_t len = rows * pitch, packet = len + 16;
  CVPixelBufferLockFlags flags = tx ? kCVPixelBufferLock_ReadOnly : 0;
  if (CVPixelBufferGetWidth(frame) != (size_t)s->width ||
      CVPixelBufferGetHeight(frame) != (size_t)s->height ||
      CVPixelBufferGetPixelFormatType(frame) !=
          (rgb ? kCVPixelFormatType_32BGRA
               : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) ||
      CVPixelBufferLockBaseAddress(frame, flags))
    return false;
  CVPixelBufferRef ref = rgb ? s->reference : NULL;
  if (ref && CVPixelBufferLockBaseAddress(ref, kCVPixelBufferLock_ReadOnly)) {
    CVPixelBufferUnlockBaseAddress(frame, flags);
    return false;
  }
  bool ok = true;
  uint8_t *data[RD_PARTS], *old[RD_PARTS];
  for (int j = 0; j < RD_PARTS; j++) {
    data[j] = pixels(frame, rgb, j, rows, pitch);
    if (!data[j]) {
      ok = false;
      break;
    }
    if (ref) {
      old[j] = pixels(ref, true, j, rows, pitch);
      if (!old[j]) {
        ok = false;
        break;
      }
      if (tx && !memcmp(old[j], data[j], len))
        kind &= ~(1u << j);
    }
  }

#ifndef RD_RECEIVER
  if (tx && ok) {
    uint16_t header = htons(kind);
    uint8_t nonce[24] = {0}, box[18];
    nonceFor(nonce, s->sequence, 0);
    ok = !crypto_secretbox_easy(box, (uint8_t *)&header, 2, nonce, s->key) &&
         bytes(s->fd, true, box, sizeof box);
  }
#endif

  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  dispatch_group_t group = dispatch_group_create();
  __block atomic_bool failed = false;
  dispatch_semaphore_t ready[RD_PARTS];
  for (int j = 0; ok && j < RD_PARTS; j++) {
    uint8_t *plain = data[j];
    if (!(kind & (1u << j))) {
      if (!ref) {
        ok = false;
        break;
      }
      if (!tx)
        memcpy(plain, old[j], len);
      continue;
    }
    uint8_t *box = s->cipher + j * packet;
    if (!tx && !bytes(s->fd, false, box, packet)) {
      ok = false;
      break;
    }
    dispatch_semaphore_t gate = ready[j] =
        tx ? dispatch_semaphore_create(0) : nil;
    dispatch_group_async(group, q, ^{
      uint8_t nonce[24] = {0};
      nonceFor(nonce, s->sequence, j + 1);
#ifndef RD_RECEIVER
      if (tx) {
        if (crypto_secretbox_easy(box, plain, len, nonce, s->key))
          atomic_store(&failed, true);
        dispatch_semaphore_signal(gate);
        return;
      }
#else
      (void)gate;
#endif
      if (crypto_secretbox_open_easy(plain, box, packet, nonce, s->key))
        atomic_store(&failed, true);
    });
  }
  if (tx)
    for (int j = 0; ok && j < RD_PARTS; j++) {
      if (!(kind & (1u << j)))
        continue;
      dispatch_semaphore_wait(ready[j], DISPATCH_TIME_FOREVER);
      ok = !atomic_load(&failed) &&
           bytes(s->fd, true, s->cipher + j * packet, packet);
    }
  // Socket failure also waits for every worker before unlocking or freeing.
  dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
  if (ref)
    CVPixelBufferUnlockBaseAddress(ref, kCVPixelBufferLock_ReadOnly);
  CVPixelBufferUnlockBaseAddress(frame, flags);
  if (!ok || atomic_load(&failed))
    return false;
  if (rgb) {
    s->reference = CVPixelBufferRetain(frame);
    if (ref)
      CVPixelBufferRelease(ref);
  }
  return true;
}

int rd_read_frame(RDWire *s, CVPixelBufferRef *out) {
  @autoreleasepool {
    *out = NULL;
    uint8_t nonce[24] = {0}, box[18];
    uint16_t header;
    nonceFor(nonce, s->sequence, 0);
    if (!bytes(s->fd, false, box, sizeof box))
      return -1;
    if (crypto_secretbox_open_easy((uint8_t *)&header, box, sizeof box, nonce,
                                   s->key))
      return -2;
    unsigned kind = ntohs(header);
    if (kind != RD_IDLE) {
      bool rgb = (kind & ~RD_ALL) == RD_RGB;
      if (!rgb && kind != (RD_VIDEO | RD_ALL))
        return -2;
      CVPixelBufferRef frame = allocateFrame(s, rgb);
      if (!frame)
        return -3;
      if (!transfer(s, frame, kind, false)) {
        CVPixelBufferRelease(frame);
        return -4;
      }
      *out = frame;
    }
    uint8_t ack = (uint8_t)s->sequence++;
    if (!bytes(s->fd, true, &ack, 1)) {
      if (*out)
        CVPixelBufferRelease(*out);
      *out = NULL;
      return -1;
    }
    return kind;
  }
}

#ifndef RD_RECEIVER
static bool confirmed(RDWire *s, uint64_t index) {
  uint8_t ack;
  return bytes(s->fd, false, &ack, 1) && ack == (uint8_t)index;
}

int rd_write_frame(RDWire *s, CVPixelBufferRef frame, unsigned kind) {
  if (kind == RD_IDLE) {
    uint8_t nonce[24] = {0}, box[18];
    uint16_t header = htons(kind);
    nonceFor(nonce, s->sequence, 0);
    if (crypto_secretbox_easy(box, (uint8_t *)&header, 2, nonce, s->key) ||
        !bytes(s->fd, true, box, sizeof box))
      return -1;
  } else if (!transfer(s, frame, kind | RD_ALL, true))
    return -1;
  // Only the previous frame must have been consumed before starting another.
  uint64_t n = s->sequence++;
  return n && !confirmed(s, n - 1) ? -1 : 0;
}

int rd_drain(RDWire *s) {
  return s->sequence && !confirmed(s, s->sequence - 1) ? -1 : 0;
}
#endif
