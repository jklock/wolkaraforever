#pragma once
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSUInteger, TKLocalServiceResult) {
    TKLocalServiceReady,
    TKLocalServiceUnavailable,
    TKLocalServiceFailed,
};
typedef void (^TKLocalServiceReply)(TKLocalServiceResult result, NSString *report);

// Bounded, sequential retries of pre-authentication connection failures only.
// This coordinator never attaches a debugger or retries memory preparation.
// Public methods run on the main thread; attempt replies may arrive anywhere.
@interface TKLocalServiceRetry : NSObject
- (instancetype)initWithTimeout:(NSTimeInterval)timeout interval:(NSTimeInterval)interval
                        attempt:(void (^)(TKLocalServiceReply))attempt;
- (void)startWithWaiting:(void (^)(void))waiting completion:(void (^)(BOOL, NSString *))completion;
- (void)cancel;
@end

typedef void (^TKLocalPortProbe)(uint16_t port, void (^reply)(NSString *report, BOOL answered));
typedef void (^TKLocalPortDiscovery)(NSTimeInterval timeout, void (^reply)(uint16_t port, NSString *note));

// Resolve the app's own service endpoint, not its identity. Probe and discovery
// replies run on main. A cancelled attempt never hands a port to the caller.
void TKResolveLocalServicePort(uint16_t defaultPort, uint16_t previousPort, BOOL (^isCurrent)(void),
                               TKLocalPortProbe probe, TKLocalPortDiscovery discover,
                               void (^completion)(uint16_t port, NSString *report));
