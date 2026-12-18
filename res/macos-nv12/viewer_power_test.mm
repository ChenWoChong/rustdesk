#import <AppKit/AppKit.h>
#include <cassert>
extern "C" void RDObserveViewerDisplay(void (*changed)(bool));
static bool awake;
static int n;
static void onScreen(bool value) {
  awake = value;
  n++;
}
int main() {
  @autoreleasepool {
    [NSApplication sharedApplication];
    RDObserveViewerDisplay(onScreen);
    dispatch_async(dispatch_get_main_queue(), ^{
      auto center = NSWorkspace.sharedWorkspace.notificationCenter;
      assert(n == 1 && awake);
      [center postNotificationName:NSWorkspaceWillSleepNotification object:nil];
      assert(!awake);
      for (int i = 0; i < 34; i++) {
        [center postNotificationName:NSWorkspaceDidWakeNotification object:nil];
        assert(!awake);
      }
      assert(n == 2);
      [center postNotificationName:NSWorkspaceScreensDidWakeNotification
                            object:nil];
      assert(awake && n == 3);
      [center postNotificationName:NSWorkspaceScreensDidSleepNotification
                            object:nil];
      assert(!awake);
      [center postNotificationName:NSWorkspaceDidWakeNotification object:nil];
      assert(!awake);
      [center postNotificationName:NSWorkspaceScreensDidWakeNotification
                            object:nil];
      assert(awake);
      puts("PASS sleep, 34 system-only notifications blocked, screen wake, "
           "display sleep + screen wake");
      exit(0);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
                     exit(1);
                   });
    [[NSRunLoop mainRunLoop] run];
  }
}
