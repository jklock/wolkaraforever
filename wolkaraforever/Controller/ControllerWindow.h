// Logs hardware press metadata and forwards events without claiming text keys.
// Some gamepads send their Share button as Print Screen; iPadOS handles that
// system gesture, and a HID usage must not be registered as a text key command.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AKControllerWindow : UIWindow
@end

NS_ASSUME_NONNULL_END
