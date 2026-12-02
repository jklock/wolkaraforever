// Opt-in, host-only lifecycle evidence. This never reads guest memory or changes execution.
#import <Foundation/Foundation.h>

BOOL WKHostLifetimeDiagnosticsEnabled(void);
void WKHostLifetimeDiagnosticsBegin(NSString *source);
void WKHostLifetimeDiagnosticsCheckpoint(NSString *event);
void WKHostLifetimeDiagnosticsMemory(NSString *checkpoint);
void WKHostLifetimeDiagnosticsFinish(BOOL success);
NSString *WKHostLifetimeDiagnosticsPath(void);
