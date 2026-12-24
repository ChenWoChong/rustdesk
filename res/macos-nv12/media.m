#import "media.h"
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#ifdef RD_DISPLAY_TEST
#import "metal_viewer.h"
#endif

@interface Capture : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, strong) id latest;
@property(nonatomic, strong) dispatch_semaphore_t ready;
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
    // Replacing an unsent frame must not queue a second wakeup.
    BOOL notify = self.latest == nil;
    self.latest = (__bridge id)frame;
    if (notify)
      dispatch_semaphore_signal(self.ready);
  }
}
@end

static Capture *capture;
void startCapture(int width, int height, BOOL rgb, BOOL session) {
  if (!CGPreflightScreenCaptureAccess()) {
    fprintf(stderr,
            "Screen recording permission required on the sending Mac.\n");
    exit(11);
  }
  capture = [Capture new];
  capture.ready = dispatch_semaphore_create(0);
  CGDirectDisplayID screen = CGMainDisplayID();
  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(screen);
  if (!mode)
    exit(12);
  size_t nativeWidth = CGDisplayModeGetPixelWidth(mode);
  size_t nativeHeight = CGDisplayModeGetPixelHeight(mode);
  CGDisplayModeRelease(mode);
  if (session &&
      (nativeWidth != (size_t)width || nativeHeight != (size_t)height))
    exit(12);
  [NSDistributedNotificationCenter.defaultCenter
      addObserverForName:@"com.apple.screenIsLocked"
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                (void)note;
                exit(12);
              }];
  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserverForName:NSWorkspaceSessionDidResignActiveNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                (void)note;
                exit(12);
              }];
  [NSNotificationCenter.defaultCenter
      addObserverForName:NSApplicationDidChangeScreenParametersNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                (void)note;
                CGDisplayModeRef next = CGDisplayCopyDisplayMode(screen);
                if (!next || screen != CGMainDisplayID() ||
                    nativeWidth != CGDisplayModeGetPixelWidth(next) ||
                    nativeHeight != CGDisplayModeGetPixelHeight(next))
                  exit(12);
                CGDisplayModeRelease(next);
              }];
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
    config.width = width;
    config.height = height;
    config.pixelFormat = rgb ? kCVPixelFormatType_32BGRA
                             : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    config.minimumFrameInterval = CMTimeMake(1, 60);
    config.queueDepth = 4;
    config.showsCursor = !session;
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

CVPixelBufferRef copyLatestFrame(double timeoutMs) {
  dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW,
                                           MAX(0, timeoutMs) * NSEC_PER_MSEC);
  if (dispatch_semaphore_wait(capture.ready, deadline))
    return NULL;
  @synchronized(capture) {
    CVPixelBufferRef frame =
        CVPixelBufferRetain((__bridge CVPixelBufferRef)capture.latest);
    capture.latest = nil;
    return frame;
  }
}

static NSWindow *window;
static AVSampleBufferDisplayLayer *layer;
static unsigned int skipped;
void startViewer(int width, int height) {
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
      if (screen.frame.size.width * screen.backingScaleFactor == width &&
          screen.frame.size.height * screen.backingScaleFactor == height) {
        window.styleMask =
            NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel;
        window.ignoresMouseEvents = YES;
        [window setFrame:screen.frame display:NO];
        break;
      }
      CGFloat scale = screen.backingScaleFactor;
      NSRect bounds =
          [window frameRectForContentRect:NSMakeRect(0, 0, width / scale,
                                                     height / scale)];
      if (NSWidth(bounds) <= NSWidth(area) &&
          NSHeight(bounds) <= NSHeight(area)) {
        bounds.origin.x = NSMidX(area) - NSWidth(bounds) / 2;
        bounds.origin.y = NSMidY(area) - NSHeight(bounds) / 2;
        [window setFrame:bounds display:NO];
        break;
      }
    }
  }
#ifdef RD_DISPLAY_TEST
  if (getenv("NV12_METAL")) {
    startMetalViewer(window, width, height);
    return;
  }
#endif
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
#ifdef RD_DISPLAY_TEST
  if (metalViewerActive()) {
    presentMetal(frame);
    return;
  }
#endif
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
#ifdef RD_DISPLAY_TEST
      if (metalViewerActive())
        reportMetalViewer();
#endif
      [NSApp terminate:nil];
    });
  });
  [NSApp run];
}
