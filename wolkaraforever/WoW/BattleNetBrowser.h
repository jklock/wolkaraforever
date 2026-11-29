#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
@interface TKBattleNetBrowser : UIViewController
+ (void)clearSavedSignInWithCompletion:(void (^)(void))completion;
// Stay signed in: opt-in. While it is on, the Battle.net web session is kept on this device -
// the same way any app that keeps you logged in does - and every Play unlocks it with Face ID or
// the passcode first. Turning it off removes the kept session.
+ (BOOL)staySignedIn;
+ (void)setStaySignedIn:(BOOL)on completion:(void (^)(void))completion;
// A launch ticket was received while Stay signed in was on, so there is a session to reuse.
+ (BOOL)hasKeptSession;
- (instancetype)initWithRegion:(NSString *)region locale:(NSString *)locale;
// Silent: never presented. The kept session is asked for a ticket off screen and the attempt
// ends after five seconds; the owner adds it as an invisible child view controller.
- (instancetype)initWithRegion:(NSString *)region locale:(NSString *)locale silent:(BOOL)silent;
@property(nonatomic, copy, nullable) void (^completion)(BOOL received);
@end
NS_ASSUME_NONNULL_END
