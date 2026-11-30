#import "BackgroundHold.h"

#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import "AKSupport.h"

static UIBackgroundTaskIdentifier AKBackgroundTask;
static BOOL AKBackgroundHasTask;
static BOOL AKBackgroundHold;
static NSTimeInterval AKBackgroundDeadline;
static NSTimeInterval AKLastGuestPoll;

static NSTimeInterval AKBackgroundNow(void) {
    return NSProcessInfo.processInfo.systemUptime;
}

static void AKBackgroundHoldRelease(NSString *reason) {
    if (!AKBackgroundHold && !AKBackgroundHasTask) return;
    AKBackgroundHold = NO;
    AKBackgroundDeadline = 0;
    UIBackgroundTaskIdentifier task = AKBackgroundTask;
    BOOL hasTask = AKBackgroundHasTask;
    AKBackgroundHasTask = NO;
    if (hasTask) {
        [UIApplication.sharedApplication endBackgroundTask:task];
    }
    AKLog(@"background hold: released (%@)", reason);
}

static void AKBackgroundHoldExpired(void) {
    AKBackgroundHoldRelease(@"time expired");
}

static void AKBackgroundHoldEnteredBackground(NSNotification *note) {
    (void)note;
    NSTimeInterval now = AKBackgroundNow();
    // The adapter is loaded while the launcher is visible too.  A recent event
    // poll is the bounded proof that a guest, rather than the home screen, is
    // active; never claim background time for an idle launcher.
    if (now - AKLastGuestPoll > 1.0 || AKBackgroundHold) return;

    BOOL testLifecycle = [NSProcessInfo.processInfo.environment[@"AK_BACKGROUND_HOLD_TEST"] isEqualToString:@"1"];
    UIApplication *application = UIApplication.sharedApplication;
    UIBackgroundTaskIdentifier task = 0;
    if (!testLifecycle) task = [application beginBackgroundTaskWithExpirationHandler:^{
        AKBackgroundHoldExpired();
    }];
    if (!testLifecycle && task == UIBackgroundTaskInvalid) {
        AKLog(@"background hold: unavailable");
        return;
    }

    NSTimeInterval remaining = application.backgroundTimeRemaining;
    NSTimeInterval bound = MIN(25.0, MAX(0.0, remaining - 2.0));
    if (testLifecycle) {
        double requested = [NSProcessInfo.processInfo.environment[@"AK_BACKGROUND_HOLD_TEST_SECONDS"] doubleValue];
        bound = requested > 0.0 ? requested : 25.0;
    }
    if (bound <= 0.0) {
        [application endBackgroundTask:task];
        AKLog(@"background hold: no usable background time");
        return;
    }
    AKBackgroundTask = task;
    AKBackgroundHasTask = !testLifecycle;
    AKBackgroundDeadline = now + bound;
    AKBackgroundHold = YES;
    AKLog(@"background hold: armed for %.1f seconds%s", bound, testLifecycle ? " (lifecycle fixture)" : "");
}

static void AKBackgroundHoldBecameActive(NSNotification *note) {
    (void)note;
    AKBackgroundHoldRelease(@"foreground");
}

void AKBackgroundHoldInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            AKBackgroundHoldEnteredBackground(note);
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            AKBackgroundHoldBecameActive(note);
        }];
        [center addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            AKBackgroundHoldBecameActive(note);
        }];
    });
}

BOOL AKBackgroundHoldIsHolding(void) {
    return AKBackgroundHold;
}

void AKBackgroundHoldAtEventPoll(void) {
    AKLastGuestPoll = AKBackgroundNow();
    while (AKBackgroundHold) {
        if (AKBackgroundNow() >= AKBackgroundDeadline) {
            AKBackgroundHoldRelease(@"bounded hold complete");
            break;
        }
        // Keep the host lifecycle responsive while the guest is stopped at the
        // poll.  No event returns to the guest until the hold releases.
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }
}

__attribute__((constructor)) static void AKBackgroundHoldLoad(void) {
    AKBackgroundHoldInstall();
}
