#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>

// Inactive Metal submission, measured on the hook the guest's renderer goes
// through.
//
// Backgrounding must not add a throttle to the guest's render loop. The game runs
// timers and networking from that loop, so a draw-path sleep disconnects a live
// session. This fixture drives a real CAMetalLayer through the lifecycle edge and
// proves the adapter leaves it alone.
//
// What it can and cannot see: an off-screen layer may hand out no drawable at
// all, so the fixture counts nils and reports them instead of pretending they are
// frames. The pacing decision happens before the drawable is asked for, so the
// timing measured here is the timing the guest would get.

// No header of its own: the adapter installs it from its constructor, and this is
// the same entry point, so the fixture can prove a second install does nothing.
extern void AKInstallMetalBackgroundPacing(void);
extern void AKBackgroundHoldInstall(void);
extern void AKBackgroundHoldAtEventPoll(void);
extern BOOL AKBackgroundHoldIsHolding(void);

static double Now(void) { return NSProcessInfo.processInfo.systemUptime; }

static void Post(NSNotificationName name) {
    [NSNotificationCenter.defaultCenter postNotificationName:name object:nil];
}

// Acquisitions per second, the worst single call, and how many came back nil.
typedef struct { double perSecond, worstMilliseconds; unsigned calls, nils; } Rate;

static Rate Measure(CAMetalLayer *layer, double seconds) {
    Rate rate = {0, 0, 0, 0};
    double began = Now(), ended = began + seconds;
    while (Now() < ended) {
        double before = Now();
        @autoreleasepool { id<CAMetalDrawable> drawable = [layer nextDrawable]; if (!drawable) rate.nils++; }
        double took = (Now() - before) * 1000.0;
        if (took > rate.worstMilliseconds) rate.worstMilliseconds = took;
        rate.calls++;
    }
    rate.perSecond = rate.calls / (Now() - began);
    return rate;
}

static void Require(BOOL value, NSString *message) {
    if (value) return;
    fprintf(stdout, "FAIL: %s\n", message.UTF8String);
    fflush(stdout);
    exit(1);
}

int main(void) {
    @autoreleasepool {
        // A fixture has no background entitlement. It exercises the same
        // lifecycle state machine with an explicitly test-only task stand-in;
        // production never holds when UIKit refuses a background task.
        setenv("AK_BACKGROUND_HOLD_TEST", "1", 1);
        setenv("AK_BACKGROUND_HOLD_TEST_SECONDS", "0.20", 1);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        fprintf(stdout, "device=%s\n", device ? device.name.UTF8String : "none");
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = device;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.drawableSize = CGSizeMake(64, 64);
        layer.framebufferOnly = YES;

        // The retained adapter entry point is deliberately inert. Calling it twice
        // must not interpose or otherwise change drawable acquisition.
        AKInstallMetalBackgroundPacing();
        AKInstallMetalBackgroundPacing();

        Rate active = Measure(layer, 1.0);
        printf("active: %.1f acquisitions/s, slowest call %.1f ms, nil=%u\n", active.perSecond, active.worstMilliseconds, active.nils);
        Require(active.perSecond > 20, @"the app is active, so acquisition must not be paced");
        // The removed background cap waited 200 ms. Simulator scheduling can
        // occasionally delay one active drawable longer than 100 ms, so retain
        // a margin below that real regression boundary instead of flaking.
        Require(active.worstMilliseconds < 190, @"an active acquisition waited like the removed 5 FPS throttle");

        Post(UIApplicationWillResignActiveNotification);
        Rate inactive = Measure(layer, 1.0);
        printf("inactive: %.1f acquisitions/s, slowest call %.1f ms, nil=%u\n", inactive.perSecond, inactive.worstMilliseconds, inactive.nils);
        Require(inactive.perSecond > 20, @"backgrounding installed a guest-loop frame cap");
        Require(inactive.worstMilliseconds < 190, @"backgrounding inserted the removed 5 FPS drawable wait");

        // A real background entry is held at the guest event-poll boundary,
        // never in Metal. The scheduled foreground notification executes while
        // the hold turns the host run loop; no event can return to the guest
        // before it releases.
        AKBackgroundHoldInstall();
        AKBackgroundHoldAtEventPoll();
        Post(UIApplicationDidEnterBackgroundNotification);
        Require(AKBackgroundHoldIsHolding(), @"a recent guest poll did not arm the bounded background hold");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            Post(UIApplicationDidBecomeActiveNotification);
        });
        double heldBefore = Now();
        AKBackgroundHoldAtEventPoll();
        Require(!AKBackgroundHoldIsHolding(), @"foreground did not release the background hold");
        Require((Now() - heldBefore) >= 0.04, @"guest poll returned before the scheduled foreground release");

        // A duplicate background notification never replaces the existing
        // bounded hold, and expiration releases it even if UIKit never sends a
        // foreground edge (the production bound is at most 25 seconds).
        setenv("AK_BACKGROUND_HOLD_TEST_SECONDS", "0.05", 1);
        Post(UIApplicationDidEnterBackgroundNotification);
        Post(UIApplicationDidEnterBackgroundNotification);
        Require(AKBackgroundHoldIsHolding(), @"background hold did not re-arm for expiration coverage");
        heldBefore = Now();
        AKBackgroundHoldAtEventPoll();
        Require(!AKBackgroundHoldIsHolding(), @"expired background hold was not released");
        Require((Now() - heldBefore) >= 0.04, @"background hold expired before its bounded duration");

        // Foregrounding has no inherited draw-path wait.
        double before = Now();
        Post(UIApplicationDidBecomeActiveNotification);
        @autoreleasepool { (void)[layer nextDrawable]; }
        double firstFrame = (Now() - before) * 1000.0;
        printf("foreground: first acquisition after %.1f ms\n", firstFrame);
        Require(firstFrame < 60, @"the first frame after the app became active inherited the background wait");

        Rate resumed = Measure(layer, 1.0);
        printf("resumed: %.1f acquisitions/s, slowest call %.1f ms, nil=%u\n", resumed.perSecond, resumed.worstMilliseconds, resumed.nils);
        Require(resumed.perSecond > 20, @"acquisition did not return to the display's own rate");

        printf("PASS: %u active and %u background acquisitions stayed unpaced; the first frame after foregrounding took %.1f ms, and %u nil drawables were counted rather than assumed\n",
               active.calls, inactive.calls, firstFrame,
               active.nils + inactive.nils + resumed.nils);
    }
    return 0;
}
