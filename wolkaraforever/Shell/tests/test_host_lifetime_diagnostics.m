#import <Foundation/Foundation.h>
#import "HostLifetimeDiagnostics.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        assert(WKHostLifetimeDiagnosticsEnabled());
        NSString *path = WKHostLifetimeDiagnosticsPath();
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
        WKHostLifetimeDiagnosticsBegin(@"fixture");
        WKHostLifetimeDiagnosticsCheckpoint(@"lifecycle-foreground");
        WKHostLifetimeDiagnosticsMemory(@"fixture");
        WKHostLifetimeDiagnosticsFinish(YES);
        NSString *record = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        assert([record containsString:@"launch-begin source=fixture"]);
        assert([record containsString:@"lifecycle-foreground"]);
        assert([record containsString:@"memory checkpoint=fixture"]);
        assert([record containsString:@"native-return success"]);
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    }
    puts("HOST_LIFETIME_DIAGNOSTICS_PASS");
    return 0;
}
