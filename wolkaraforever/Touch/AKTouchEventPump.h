#import <UIKit/UIKit.h>
#include <limits.h>

// Stops one run loop call where it would go to sleep. The depth keeps it to that call: a loop that a
// callback runs inside it (an alert, a wait) enters the same mode one level deeper and is left alone.
static inline void AKTurnObserved(__unused CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info) {
    int *depth = info;
    if (activity == kCFRunLoopEntry) ++*depth;
    else if (activity == kCFRunLoopExit) --*depth;
    else if (*depth == 1) CFRunLoopStop(CFRunLoopGetCurrent());
}

// One complete turn of `mode` that never waits. What is ready is serviced first, with zero-duration
// calls (bounded, so a source that is always ready cannot hold the game). Those skip the
// before-waiting observers, where UIKit finishes deferred work, so the last call runs up to them and
// is stopped there, after every other observer. The 1 ms is only a limit.
static inline void AKRunCompleteTurn(CFStringRef mode) {
    for (int i = 0; i < 8 && CFRunLoopRunInMode(mode, 0, true) == kCFRunLoopRunHandledSource; i++) {}
    int depth = 0;
    CFRunLoopObserverContext context = {0, &depth, NULL, NULL, NULL};
    CFRunLoopObserverRef observer = CFRunLoopObserverCreate(NULL,
        kCFRunLoopEntry | kCFRunLoopBeforeWaiting | kCFRunLoopExit, true, LONG_MAX, AKTurnObserved, &context);
    CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, mode);
    CFRunLoopRunInMode(mode, .001, false);
    CFRunLoopObserverInvalidate(observer);
    CFRelease(observer);
}

// A desktop loop can own the main thread indefinitely. While a mouse button is held
// or native controls are being configured, give UIKit complete turns in both modes.
// Pointer drags, sliders and scroll views route work outside the default mode.
// The game asks at least once a frame, so this must not wait: 1 ms in each mode cost it
// over 2 ms of every frame in which the camera was turned with a button held.
// Keep the existing single turn when the panel/editor is closed.
static inline void AKPumpTouchEvents(BOOL tracking) {
    if (!tracking) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false); return; }
    AKRunCompleteTurn(kCFRunLoopDefaultMode);
    AKRunCompleteTurn((__bridge CFStringRef)UITrackingRunLoopMode);
}

// For a game that asked to wait for its next event: the same turns, sleeping up to 1 ms in each mode.
static inline void AKWaitForTouchEvents(void) {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, .001, false);
    CFRunLoopRunInMode((__bridge CFStringRef)UITrackingRunLoopMode, .001, false);
}
