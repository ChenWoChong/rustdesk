#pragma once
#import <CoreVideo/CoreVideo.h>
#include <stdint.h>

#define RD_PARTS 12
#define RD_ALL ((1u << RD_PARTS) - 1)
#define RD_IDLE 0x8000
#define RD_VIDEO 0x4000
#define RD_RGB 0x2000

// Each complete record starts with an authenticated type and strip mask.
// ID 0 is the header; 1..12 are non-overlapping payload nonces.
typedef struct RDWire RDWire;
RDWire *rd_wire_new(int fd, const uint8_t *key, int width, int height);
void rd_wire_free(RDWire *wire);
int rd_read_frame(RDWire *wire, CVPixelBufferRef *out);
int rd_write_frame(RDWire *wire, CVPixelBufferRef frame, unsigned kind);
int rd_drain(RDWire *wire);
