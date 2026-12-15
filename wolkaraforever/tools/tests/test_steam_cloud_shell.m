#import <Foundation/Foundation.h>
#import "ProcessEnd.h"
#include <assert.h>
#include <unistd.h>

static BOOL timedOut;
#define WKLog(category, message) do { (void)(category); (void)(message); timedOut = YES; } while (0)

@interface TKSteamCloudCoordinator : NSObject
@property(nonatomic) BOOL slow;
@property(atomic) BOOL callbackRan;
@end
@implementation TKSteamCloudCoordinator
- (void)flush {
    if (self.slow) { sleep(21); return; }
    dispatch_semaphore_t callback = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        self.callbackRan = YES;
        dispatch_semaphore_signal(callback);
    });
    assert(!dispatch_semaphore_wait(callback, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
}
@end

/* SHIPPING_FLUSH_HELPER */

int main(int argc, const char **argv) { @autoreleasepool {
    assert(argc == 2);
    FlushSteamCloud(nil);
    assert(!timedOut);
    TKSteamCloudCoordinator *coordinator = [TKSteamCloudCoordinator new];
    coordinator.slow = !strcmp(argv[1], "timeout");
    __block BOOL done = NO;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    // Match the imported runtime's observer budget; no guest or provider is involved.
    pe_deadline(91, 30);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        FlushSteamCloud(coordinator);
        dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    });
    while (!done) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    double took = CFAbsoluteTimeGetCurrent() - start;
    if (coordinator.slow) {
        assert(timedOut && took >= 19.5 && took < 25);
        puts("Steam Cloud Shell: delayed flush times out without claiming sync success: PASS");
    } else {
        assert(coordinator.callbackRan && !timedOut && took < 2);
        puts("Steam Cloud Shell: main callback remains responsive during background final flush: PASS");
    }
    fflush(stdout);
    // The runtime shortens the budget again after the observer returns.
    pe_deadline(0, 0.05);
    for (;;) pause();
} }
