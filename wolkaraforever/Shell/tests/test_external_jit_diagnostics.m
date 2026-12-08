#import <Foundation/Foundation.h>
#import "ExternalJITDiagnostics.h"
#include <assert.h>
#include <string.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        NSString *path = WKExternalJITDiagnosticsPath();
        assert(path.length);
        WKExternalJITDiagnosticsBegin(@"saved");
        WKExternalJITDiagnosticsCheckpoint(@"native-startup-entered");
        WKExternalJITDiagnosticsMemory(@"fixture");
        NSString *expected;
        if (!strcmp(argv[1], "guest-zero")) {
            WKExternalJITDiagnosticsFinish(YES, YES, 0);
            expected = @"native-return guest-exit code=0";
        } else if (!strcmp(argv[1], "guest-nonzero")) {
            WKExternalJITDiagnosticsFinish(NO, YES, 17);
            expected = @"native-return guest-exit code=17";
        } else if (!strcmp(argv[1], "initializer-only")) {
            WKExternalJITDiagnosticsFinish(YES, NO, 0);
            expected = @"native-return success";
        } else {
            assert(!strcmp(argv[1], "failed-start"));
            WKExternalJITDiagnosticsFinish(NO, NO, 0);
            expected = @"native-return stopped";
        }
        NSString *record = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        assert([record containsString:@"launch-begin source=saved"]);
        assert([record containsString:@"native-startup-entered"]);
        assert([record containsString:@"memory checkpoint=fixture footprint="]);
        assert([record containsString:expected]);
    }
    return 0;
}
