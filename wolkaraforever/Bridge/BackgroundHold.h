#import <Foundation/Foundation.h>

// A bounded UIKit background task holds a running guest at its next AppKit
// event poll.  It prevents background GPU submission for a short lock without
// adding a render-path delay (which also slows the guest's networking).
FOUNDATION_EXPORT void AKBackgroundHoldInstall(void);
FOUNDATION_EXPORT void AKBackgroundHoldAtEventPoll(void);
FOUNDATION_EXPORT BOOL AKBackgroundHoldIsHolding(void);
