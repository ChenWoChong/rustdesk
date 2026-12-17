#import "wire.h"
#include <arpa/inet.h>
#include <assert.h>
#include <dispatch/dispatch.h>
#include <sodium.h>
#include <sys/socket.h>
#include <unistd.h>

// No incomplete or unauthenticated image may reach the texture callback.
static void rejected(bool truncate) {
  int sockets[2];
  assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
  unsigned char key[32];
  randombytes_buf(key, sizeof key);
  RDWire *reader = rd_wire_new(sockets[0], key, 3840, 2160);
  assert(reader);
  int writer = sockets[1];
  unsigned char *secret = key;
  dispatch_group_t group = dispatch_group_create();
  dispatch_group_async(group, dispatch_get_global_queue(0, 0), ^{
    unsigned char nonce[24] = {0}, header[18];
    uint16_t video = htons(RD_VIDEO | RD_ALL);
    assert(!crypto_secretbox_easy(header, (unsigned char *)&video, 2, nonce,
                                  secret));
    assert(write(writer, header, sizeof header) == sizeof header);
    size_t length = 3840 * 2160 * 3 / 2 / RD_PARTS;
    unsigned char *pixels = calloc(length, 1), *block = malloc(length + 16);
    for (int n = 1; n <= RD_PARTS; ++n) {
      nonce[7] = n;
      assert(!crypto_secretbox_easy(block, pixels, length, nonce, secret));
      if (n == RD_PARTS) {
        if (truncate)
          break;
        block[length] ^= 1;
      }
      size_t sent = 0;
      while (sent < length + 16) {
        ssize_t size = write(writer, block + sent, length + 16 - sent);
        assert(size > 0);
        sent += size;
      }
    }
    free(pixels);
    free(block);
    close(writer);
  });
  CVPixelBufferRef frame = NULL;
  assert(rd_read_frame(reader, &frame) == -4 && !frame);
  dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
  rd_wire_free(reader);
  close(sockets[0]);
}

int main(void) {
  assert(sodium_init() >= 0);
  rejected(true);
  rejected(false);
  return 0;
}
