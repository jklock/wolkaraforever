// Runs in the simulator app with the actual released AdiBags ZIPs bundled by
// test_addon_hub_live.sh --real-import. No third-party files are committed.
#import <UIKit/UIKit.h>
#import "AddonManager.h"

@interface TKAddonArchive : NSObject
+ (BOOL)extractArchiveAtURL:(NSURL *)url toDirectoryURL:(NSURL *)destination error:(NSError **)error;
@end
@interface TKWoWAddonManagerViewController (RealImportQA)
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls;
@end

static BOOL WaitFor(BOOL (^condition)(void)) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:60];
    while (deadline.timeIntervalSinceNow>0) {
        if (condition()) return YES;
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return condition();
}
static BOOL Check(BOOL ok, const char *label) {
    printf("REAL IMPORT %s %s\n",ok?"PASS":"FAIL",label);
    fflush(stdout);
    return ok;
}
// Compare every regular file against the independently extracted release, including
// nested libraries and Lua files. Folder existence alone cannot pass this check.
static BOOL SameTree(NSString *source, NSString *destination) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSDirectoryEnumerator *files=[fm enumeratorAtPath:source];
    NSUInteger count=0;
    for (NSString *relative in files) {
        NSString *a=[source stringByAppendingPathComponent:relative];
        NSString *b=[destination stringByAppendingPathComponent:relative];
        BOOL directory=NO;
        if (![fm fileExistsAtPath:a isDirectory:&directory]) return NO;
        if (directory) {
            BOOL other=NO;
            if (![fm fileExistsAtPath:b isDirectory:&other] || !other) return NO;
        } else {
            NSData *expected=[NSData dataWithContentsOfFile:a options:NSDataReadingMappedIfSafe error:NULL];
            NSData *actual=[NSData dataWithContentsOfFile:b options:NSDataReadingMappedIfSafe error:NULL];
            if (!expected || ![expected isEqual:actual]) return NO;
            count++;
        }
    }
    return count>0 && [[fm subpathsAtPath:source] count]==[[fm subpathsAtPath:destination] count];
}

BOOL TKRunRealAddonImportQA(UIWindow *window) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *docs=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
    NSString *root=[docs stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *addons=[root stringByAppendingPathComponent:@"Game/Interface/AddOns"];
    if (!Check([fm createDirectoryAtPath:addons withIntermediateDirectories:YES attributes:nil error:NULL],"create isolated game directory")) return NO;
    @try {
        NSURL *old=[NSBundle.mainBundle URLForResource:@"AdiBags-v1.10.28" withExtension:@"zip"];
        NSURL *next=[NSBundle.mainBundle URLForResource:@"AdiBags-v1.10.29" withExtension:@"zip"];
        if (!Check(old && next,"both official release archives bundled")) return NO;
        NSString *expected=[root stringByAppendingPathComponent:@"expected"];
        if (!Check([TKAddonArchive extractArchiveAtURL:next toDirectoryURL:[NSURL fileURLWithPath:expected] error:NULL],
                   "extract reference release")) return NO;
        TKWoWAddonManagerViewController *page=[[TKWoWAddonManagerViewController alloc] initWithAddOnsDirectory:addons edition:@"wowf"];
        window.rootViewController=[[UINavigationController alloc] initWithRootViewController:page];
        [window makeKeyAndVisible];
        // Deliver the same array that the Files picker returns to the shipping delegate.
        [page documentPicker:nil didPickDocumentsAtURLs:@[old,next]];
        if (!Check(WaitFor(^BOOL { return [page.presentedViewController isKindOfClass:UIAlertController.class]; }),
                   "second selected ZIP asks for replacement")) return NO;
        UIAlertController *alert=(UIAlertController *)page.presentedViewController;
        UIAlertAction *replace=nil;
        for (UIAlertAction *action in alert.actions) if (action.style==UIAlertActionStyleDestructive) replace=action;
        if (!Check(replace && [fm fileExistsAtPath:[addons stringByAppendingPathComponent:@"AdiBags/AdiBags.toc"]],
                   "first release installed before confirmation")) return NO;
        void (^handler)(UIAlertAction *)=[replace valueForKey:@"handler"];
        if (!Check(handler!=nil,"replacement action has a handler")) return NO;
        [alert dismissViewControllerAnimated:NO completion:^{ handler(replace); }];
        if (!Check(WaitFor(^BOOL {
            NSData *a=[NSData dataWithContentsOfFile:[expected stringByAppendingPathComponent:@"AdiBags/AdiBags.toc"]];
            NSData *b=[NSData dataWithContentsOfFile:[addons stringByAppendingPathComponent:@"AdiBags/AdiBags.toc"]];
            return a && [a isEqual:b] && page.visibleRecords.count==1 && page.view.userInteractionEnabled;
        }),"confirmed replacement completed")) return NO;
        for (NSString *folder in @[@"AdiBags",@"AdiBags_Config"])
            if (!Check(SameTree([expected stringByAppendingPathComponent:folder],[addons stringByAppendingPathComponent:folder]),
                       [[@"installed files match release: " stringByAppendingString:folder] UTF8String])) return NO;
        TKAddonRecord *record=page.visibleRecords.firstObject;
        if (!Check(record.managed && record.folders.count==2,"both folders tracked as one package")) return NO;
        TKAddonStore *store=[page valueForKey:@"store"];
        if (!Check([store setDisabled:YES record:record error:NULL] &&
                   ![fm fileExistsAtPath:[addons stringByAppendingPathComponent:@"AdiBags"]] &&
                   ![fm fileExistsAtPath:[addons stringByAppendingPathComponent:@"AdiBags_Config"]],"disable removes both folders")) return NO;
        if (!Check([store setDisabled:NO record:store.records.firstObject error:NULL] &&
                   SameTree([expected stringByAppendingPathComponent:@"AdiBags"],[addons stringByAppendingPathComponent:@"AdiBags"]) &&
                   SameTree([expected stringByAppendingPathComponent:@"AdiBags_Config"],[addons stringByAppendingPathComponent:@"AdiBags_Config"]),
                   "restore preserves both complete folders")) return NO;
        return Check([store removeRecord:store.records.firstObject error:NULL] &&
                     ![fm fileExistsAtPath:[addons stringByAppendingPathComponent:@"AdiBags"]] &&
                     ![fm fileExistsAtPath:[addons stringByAppendingPathComponent:@"AdiBags_Config"]],
                     "remove deletes both managed folders");
    } @finally { [fm removeItemAtPath:root error:NULL]; }
}
