#import "media.h"
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

@interface Capture : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, strong) id latest;
@end

@implementation Capture
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
  fprintf(stderr, "Capture stopped: %s\n",
          error.localizedDescription.UTF8String);
  exit(12);
}
- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sample
                   ofType:(SCStreamOutputType)type {
  if (!CMSampleBufferIsValid(sample))
    return;
  NSArray *metadata =
      (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample,
                                                                  false);
  NSNumber *status = metadata.firstObject[SCStreamFrameInfoStatus];
  if (!status || status.integerValue != SCFrameStatusComplete)
    return;
  CVPixelBufferRef frame = CMSampleBufferGetImageBuffer(sample);
  if (!frame)
    return;
  @synchronized(self) {
    self.latest = (__bridge id)frame;
  }
}
@end

static Capture *capture;
void startCapture(void) {
  if (!CGPreflightScreenCaptureAccess()) {
    fprintf(stderr,
            "Screen recording permission required on the sending Mac.\n");
    exit(11);
  }
  capture = [Capture new];
  void (^setup)(SCShareableContent *,
                NSError *) = ^(SCShareableContent *content, NSError *error) {
    SCDisplay *display = nil;
    for (SCDisplay *d in content.displays)
      if (d.displayID == CGMainDisplayID())
        display = d;
    if (!display) {
      fprintf(stderr, "No main display available: %s\n",
              error ? error.localizedDescription.UTF8String : "not found");
      exit(12);
    }
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display
                                                      excludingWindows:@[]];
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.width = 3840;
    config.height = 2160;
    config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    config.minimumFrameInterval = CMTimeMake(1, 60);
    config.queueDepth = 4;
    config.showsCursor = YES;
    capture.stream = [[SCStream alloc] initWithFilter:filter
                                        configuration:config
                                             delegate:capture];
    NSError *err = nil;
    if (![capture.stream
               addStreamOutput:capture
                          type:SCStreamOutputTypeScreen
            sampleHandlerQueue:dispatch_queue_create("nv12.capture",
                                                     DISPATCH_QUEUE_SERIAL)
                         error:&err]) {
      fprintf(stderr, "Cannot register screen output: %s\n",
              err.localizedDescription.UTF8String);
      exit(12);
    }
    [capture.stream startCaptureWithCompletionHandler:^(NSError *e) {
      if (e) {
        fprintf(stderr, "Cannot start capture: %s\n",
                e.localizedDescription.UTF8String);
        exit(12);
      }
    }];
  };
  [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                             onScreenWindowsOnly:YES
                                               completionHandler:setup];
}

CVPixelBufferRef copyLatestFrame(void) {
  @synchronized(capture) {
    if (!capture.latest)
      return NULL;
    CVPixelBufferRef frame =
        CVPixelBufferRetain((__bridge CVPixelBufferRef)capture.latest);
    capture.latest = nil;
    return frame;
  }
}

static NSWindow *window;
static AVSampleBufferDisplayLayer *layer;
static unsigned int skipped;
void startViewer(void) {
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  window = [[NSPanel alloc]
      initWithContentRect:NSMakeRect(0, 0, 960, 540)
                styleMask:NSWindowStyleMaskNonactivatingPanel |
                          NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                          NSWindowStyleMaskResizable
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.title = @"RustDesk · NV12";
  window.level = NSFloatingWindowLevel;
  window.hidesOnDeactivate = NO;
  window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                              NSWindowCollectionBehaviorFullScreenAuxiliary;
  [window center];
  if (getenv("NV12_NATIVE_SIZE")) {
    for (NSScreen *screen in NSScreen.screens) {
      NSRect area = screen.visibleFrame;
      CGFloat scale = screen.backingScaleFactor;
      NSRect bounds = [window
          frameRectForContentRect:NSMakeRect(0, 0, 3840 / scale, 2160 / scale)];
      if (NSWidth(bounds) <= NSWidth(area) &&
          NSHeight(bounds) <= NSHeight(area)) {
        bounds.origin.x = NSMidX(area) - NSWidth(bounds) / 2;
        bounds.origin.y = NSMidY(area) - NSHeight(bounds) / 2;
        [window setFrame:bounds display:NO];
        break;
      }
    }
  }
  layer = [AVSampleBufferDisplayLayer layer];
  layer.videoGravity = AVLayerVideoGravityResizeAspect;
  window.contentView.wantsLayer = YES;
  window.contentView.layer = layer;
  [[NSNotificationCenter defaultCenter]
      addObserverForName:NSWindowWillCloseNotification
                  object:window
                   queue:nil
              usingBlock:^(NSNotification *notification) {
                (void)notification;
                exit(0);
              }];
  [window orderFrontRegardless];
}

// Keep the layer and its last image across size changes. Only enqueue complete,
// authenticated buffers. Never flush the old image before the next one arrives.
void present(CVPixelBufferRef frame) {
  if (!layer)
    return;
  CMVideoFormatDescriptionRef format = NULL;
  CMSampleBufferRef sample = NULL;
  CMSampleTimingInfo timing = {kCMTimeInvalid,
                               CMClockGetTime(CMClockGetHostTimeClock()),
                               kCMTimeInvalid};
  if (CMVideoFormatDescriptionCreateForImageBuffer(NULL, frame, &format) ||
      CMSampleBufferCreateReadyWithImageBuffer(NULL, frame, format, &timing,
                                               &sample))
    exit(13);
  CFRelease(format);
  NSArray *metadata =
      (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, true);
  [metadata.firstObject
      setObject:@YES
         forKey:(__bridge NSString *)kCMSampleAttachmentKey_DisplayImmediately];
  dispatch_sync(dispatch_get_main_queue(), ^{
    if (layer.status == AVQueuedSampleBufferRenderingStatusFailed) {
      fprintf(stderr, "Display failed: %s\n",
              layer.error.localizedDescription.UTF8String);
      exit(13);
    }
    if (layer.readyForMoreMediaData)
      [layer enqueueSampleBuffer:sample];
    else
      skipped++;
  });
  CFRelease(sample);
}

void runWindow(void (^worker)(void)) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    worker();
    dispatch_async(dispatch_get_main_queue(), ^{
      if (layer)
        fprintf(stderr, "display_queue_skips=%u\n", skipped);
      [NSApp terminate:nil];
    });
  });
  [NSApp run];
}
