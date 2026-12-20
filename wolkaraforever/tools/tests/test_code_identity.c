// The actual upstream adapter must ask the system about the original bundle;
// a synthetic system implementation proves that no result is accepted locally.
#include <CoreFoundation/CoreFoundation.h>
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef int32_t OSStatus;
extern OSStatus SecCodeCopySelf(uint32_t flags, CFTypeRef *result);
static const char *bundle;
static unsigned calls;
static OSStatus systemStatus;

const char *AKGuestBundlePath(void) { return bundle; }
void AKLogC(const char *format, ...) { (void)format; }

OSStatus SecStaticCodeCreateWithPath(CFURLRef url, uint32_t flags, CFTypeRef *result) {
    calls++;
    assert(flags == 0 && result && *result == NULL);
    assert(CFURLIsFileReferenceURL(url) == false && CFURLHasDirectoryPath(url));
    CFStringRef path = CFURLCopyFileSystemPath(url, kCFURLPOSIXPathStyle);
    char actual[256];
    assert(CFStringGetCString(path, actual, sizeof actual, kCFStringEncodingUTF8));
    CFRelease(path);
    assert(strcmp(actual, bundle) == 0);
    if (!systemStatus) *result = CFRetain(CFSTR("synthetic system code identity"));
    return systemStatus;
}

int main(void) {
    assert(SecCodeCopySelf(0, NULL) == -50 && !calls);
    CFTypeRef result = CFSTR("must be cleared");
    assert(SecCodeCopySelf(0, &result) == -67065 && !result && !calls);
    bundle = "/synthetic/Original.app";
    systemStatus = -67061;
    assert(SecCodeCopySelf(0, &result) == systemStatus && !result && calls == 1);
    systemStatus = 0;
    assert(SecCodeCopySelf(0, &result) == 0 && result && calls == 2);
    assert(CFEqual(result, CFSTR("synthetic system code identity")));
    CFRelease(result);
    bundle = "/synthetic/Other Original.app";
    assert(SecCodeCopySelf(0, &result) == 0 && result && calls == 3);
    CFRelease(result);
    puts("CODE IDENTITY PASS: original bundle path, null/missing inputs, system failure preserved, system identity returned, no local acceptance");
    return 0;
}
