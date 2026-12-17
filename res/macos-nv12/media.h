#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

void startCapture(void);
CVPixelBufferRef copyLatestFrame(void) CF_RETURNS_RETAINED;
void startViewer(void);
void present(CVPixelBufferRef frame);
void runWindow(void (^worker)(void));
