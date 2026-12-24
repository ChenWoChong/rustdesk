#pragma once
#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>

void startMetalViewer(NSWindow *window, int width, int height);
BOOL metalViewerActive(void);
void presentMetal(CVPixelBufferRef frame);
void reportMetalViewer(void);
