// WolkaraForever layer: the window that watches for the Share button.

#import "ControllerWindow.h"

#import "../App/WolkaraForeverLog.h"

// Both channels; see ControllerInspector.m for why.
#if __has_include("AKSupport.h")
#import "AKSupport.h"
#define AKCWLog(...) do { AKLog(__VA_ARGS__); WKLog("input", __VA_ARGS__); } while (0)
#else
#define AKCWLog(...) do { NSLog(@"[ak] %@", [NSString stringWithFormat:__VA_ARGS__]); WKLog("input", __VA_ARGS__); } while (0)
#endif

@implementation AKControllerWindow

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    for (UIPress *press in presses) {
        UIKey *key = press.key;
        if (!key) { AKCWLog(@"window: press with no key (type=%ld)", (long)press.type); continue; }
        AKCWLog(@"window: press usage=%lu mods=%lu",
                (unsigned long)key.keyCode, (unsigned long)key.modifierFlags);
    }
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    for (UIPress *press in presses) {
        UIKey *key = press.key;
        if (key) AKCWLog(@"window: release usage=%lu", (unsigned long)key.keyCode);
    }
    [super pressesEnded:presses withEvent:event];
}

@end
