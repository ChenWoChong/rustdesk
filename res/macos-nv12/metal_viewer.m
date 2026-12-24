// Standalone 1:1 NV12 experiment. Never linked into the RustDesk client.
#import "metal_viewer.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

static CAMetalLayer *surface;
static id<MTLCommandQueue> commands;
static id<MTLRenderPipelineState> pipeline;
static CVMetalTextureCacheRef cache;
static unsigned submitted, completed, presented;
static double gpuMS[600], presentMS[600];

static NSString *const shader =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "vertex float4 triangle(uint i [[vertex_id]]) {\n"
     "  return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);\n"
     "}\n"
     "fragment float4 nv12(float4 p [[position]], texture2d<float> y [[texture(0)]],\n"
     "                     texture2d<float> uv [[texture(1)]]) {\n"
     "  constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);\n"
     "  float l = (y.read(uint2(p.xy)).r * 255 - 16) / 219;\n"
     "  float2 c = (uv.sample(s, p.xy * 0.5).rg * 255 - 128) / 224;\n"
     "  return float4(l + 1.5748*c.y, l - 0.187324*c.x - 0.468124*c.y,\n"
     "                l + 1.8556*c.x, 1);\n"
     "}";

BOOL metalViewerActive(void) { return surface != nil; }

void startMetalViewer(NSWindow *window, int width, int height) {
  NSView *view = window.contentView;
  NSSize pixels = [view convertSizeToBacking:view.bounds.size];
  if (pixels.width != width || pixels.height != height || !window.ignoresMouseEvents) {
    fprintf(stderr, "Metal test requires NV12_NATIVE_SIZE=1 and a matching display\n");
    exit(13);
  }
  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  NSError *error = nil;
  id<MTLLibrary> library = [device newLibraryWithSource:shader options:nil error:&error];
  MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
  desc.vertexFunction = [library newFunctionWithName:@"triangle"];
  desc.fragmentFunction = [library newFunctionWithName:@"nv12"];
  desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
  if (desc.vertexFunction && desc.fragmentFunction)
    pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  commands = [device newCommandQueue];
  if (!pipeline || !commands ||
      CVMetalTextureCacheCreate(NULL, NULL, device, NULL, &cache)) {
    NSLog(@"Metal test unavailable: %@", error);
    exit(13);
  }
  surface = [CAMetalLayer layer];
  surface.device = device;
  surface.colorspace = window.screen.colorSpace.CGColorSpace;
  surface.pixelFormat = MTLPixelFormatBGRA8Unorm;
  surface.contentsScale = window.backingScaleFactor;
  surface.drawableSize = pixels;
  view.wantsLayer = YES;
  view.layer = surface;
  [window orderFrontRegardless];
}

void presentMetal(CVPixelBufferRef frame) {
  if (CVPixelBufferGetPixelFormatType(frame) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
      CVPixelBufferGetWidth(frame) != surface.drawableSize.width ||
      CVPixelBufferGetHeight(frame) != surface.drawableSize.height || submitted >= 600) {
    fprintf(stderr, "Expected a fixed-size NV12 test stream\n");
    exit(13);
  }
  double start = CACurrentMediaTime();
  id<CAMetalDrawable> drawable = [surface nextDrawable];
  id<MTLCommandBuffer> buffer = [commands commandBuffer];
  if (!drawable || !buffer)
    exit(13);
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
  if (!encoder)
    exit(13);
  [encoder setRenderPipelineState:pipeline];
  // Keep both wrappers and the pool buffer alive until GPU reads finish.
  NSMutableArray *resources = [NSMutableArray arrayWithObject:(__bridge id)frame];
  for (int i = 0; i < 2; ++i) {
    CVMetalTextureRef ref = NULL;
    if (CVMetalTextureCacheCreateTextureFromImage(
            NULL, cache, frame, NULL, i ? MTLPixelFormatRG8Unorm : MTLPixelFormatR8Unorm,
            CVPixelBufferGetWidthOfPlane(frame, i), CVPixelBufferGetHeightOfPlane(frame, i),
            i, &ref) || !ref || !CVMetalTextureGetTexture(ref))
      exit(13);
    [encoder setFragmentTexture:CVMetalTextureGetTexture(ref) atIndex:i];
    [resources addObject:CFBridgingRelease(ref)];
  }
  [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [encoder endEncoding];
  [buffer addCompletedHandler:^(id<MTLCommandBuffer> b) {
    [resources removeAllObjects];
    if (b.status == MTLCommandBufferStatusError) {
      NSLog(@"Metal render failed: %@", b.error);
      exit(13);
    }
    @synchronized (surface) {
      if (b.GPUStartTime > 0 && b.GPUEndTime >= b.GPUStartTime)
        gpuMS[completed++] = (b.GPUEndTime - b.GPUStartTime) * 1000;
    }
  }];
  [drawable addPresentedHandler:^(id<MTLDrawable> d) {
    double t = d.presentedTime;
    if (t >= start && t <= CACurrentMediaTime()) {
      @synchronized (surface) {
        presentMS[presented++] = (t - start) * 1000;
      }
    }
  }];
  [buffer presentDrawable:drawable];
  [buffer commit];
  submitted++;
}

void reportMetalViewer(void) {
  @synchronized (surface) {
    fprintf(stderr, "metal submitted=%u gpu=%u presented=%u\n", submitted, completed, presented);
    for (unsigned i = 0; i < completed; i++)
      fprintf(stderr, "gpu_ms %.3f\n", gpuMS[i]);
    for (unsigned i = 0; i < presented; i++)
      fprintf(stderr, "present_ms %.3f\n", presentMS[i]);
  }
}
