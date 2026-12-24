#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

void startCapture(int width, int height, BOOL rgb, BOOL session);
CVPixelBufferRef copyLatestFrame(double timeoutMs) CF_RETURNS_RETAINED;
void startViewer(int width, int height);
void present(CVPixelBufferRef frame);
void runWindow(void (^worker)(void));
