#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Exercises the shipped Add-on Hub on a fabricated installation. Default fixture mode
// uses synthetic provider responses at the URLSession boundary and real WebKit/archive
// transactions with a loopback page. A separate opt-in can use the real provider API.
BOOL TKAddonHubLiveRequested(void);

// Fixture success requires every assertion; the opt-in provider run can report unmeasured cases.
BOOL TKAddonHubLiveRun(UIWindow *window, void (^capture)(NSString *name));

NS_ASSUME_NONNULL_END
