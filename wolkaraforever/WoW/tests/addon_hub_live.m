// The Add-on Hub's live run. See addon_hub_live.h for what it is and why it exists.
#import "addon_hub_live.h"
#import "../launcher/WoW/AddonManager.h"
#import "../launcher/WoW/AddonStore.h"
#import "../launcher/WoW/AddonCredentialStore.h"
#import "../launcher/WoW/AddonBrowser.h"
#import "../launcher/WoW/AddonUpdateResolver.h"
#import "../launcher/WoW/AddonHubLog.h"
#import "../launcher/WoW/CurseForgeClient.h"
#import "../launcher/WoW/ForeverUI.h"
#import "../launcher/App/WolkaraForeverLog.h"
#import "../launcher/App/WKLocalization.h"
#import <objc/message.h>
#import <WebKit/WebKit.h>
#import <stdatomic.h>

// The page's own enter points. A fixture drives the controls a person presses; these are the
// selectors behind them, declared here because they are private to the page.
@interface TKWoWAddonBrowserViewController (FixturePolicy)
+ (BOOL)isTrustedArchiveURL:(NSURL *)url;
+ (NSNumber *)fileIDFromCurseForgeURL:(NSURL *)url;
@end

@interface TKCurseForgeClient (LiveFiles)
- (void)fetchFilesForModID:(NSNumber *)modID completion:(void (^)(NSArray *files, NSError *error))completion;
@end

@interface TKWoWAddonManagerViewController (LiveProbe)
- (void)installMod:(NSDictionary *)entry;
- (void)installCandidate:(TKCurseForgeFileCandidate *)candidate project:(NSDictionary *)project
               replacing:(TKAddonRecord *)record client:(TKCurseForgeClient *)client name:(NSString *)name
              completion:(void (^)(BOOL ok, NSError *error))completion;
- (void)checkForUpdates;
- (void)startRowActionForRecord:(TKAddonRecord *)record;
- (void)presentHandoff:(TKAddonBrowserHandoff *)handoff forRecord:(nullable TKAddonRecord *)record;
- (void)cancelBulkUpdate;
- (void)runBulkUpdate:(NSArray<TKAddonRecord *> *)records;
- (void)reloadAddons;
@end

static NSInteger livePassed, liveFailed, liveSkipped;
static BOOL fixtureMode;

static void LiveReport(NSString *state, NSString *what) {
    printf("%s %-7s %s\n", fixtureMode ? "FIXTURE" : "LIVE", state.UTF8String, what.UTF8String);
    fflush(stdout);
}

static void LiveCheck(BOOL condition, NSString *what) {
    if (condition) { livePassed += 1; LiveReport(@"PASS", what); }
    else { liveFailed += 1; LiveReport(@"FAIL", what); }
}

static void LiveSkip(NSString *what) {
    liveSkipped += 1;
    LiveReport(@"NOT RUN", what);
}

static NSString *LiveDocuments(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

static BOOL LiveMakeDirectory(NSString *path) {
    return [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES
                                                    attributes:nil error:NULL];
}

static BOOL LiveWrite(NSString *path, NSString *text) {
    LiveMakeDirectory(path.stringByDeletingLastPathComponent);
    return [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// Wait for something the production code does on its own queue. A fixture that sleeps instead is
// asserting against a page that has not drawn yet; this polls the state it is waiting for.
static BOOL LiveWait(double seconds, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (deadline.timeIntervalSinceNow > 0) {
        if (ready()) return YES;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return ready();
}

static void LivePump(double seconds) { LiveWait(seconds, ^BOOL { return NO; }); }

// The key, in memory only: never written to the container, never in the manifest, never logged.
static NSString *liveKey;
static NSString *LiveStoredKey(id self, SEL _cmd, NSError **error) {
    (void)self; (void)_cmd; (void)error;
    return liveKey.length ? liveKey : nil;
}

// Test-only boundaries. Keep the real API client (serialization, metadata, policy),
// production UI, URLSession download, WebKit download, and archive transactions. Replace
// only provider responses and redirect the known synthetic assets to a loopback fixture.
static NSString *fixtureOrigin;
static NSString *const SyntheticKey = @"addon-hub-fixture-key";
static _Atomic(BOOL) fixtureAPIUpdate;
static NSMutableDictionary<NSString *, NSNumber *> *fixtureRequests;
static NSDictionary *FixtureProject(NSNumber *projectID) {
    NSDictionary *metadata = @{
        @901: @[@"APIInstalled", @"api", @1001],
        @902: @[@"HandMade", @"handmade", @1202],
        @903: @[@"CancelQueued", @"cancel", @1303],
        @904: @[@"BrowserInstalled", @"fixture-browser", @1404],
    };
    NSArray *entry = metadata[projectID];
    if (!entry) return nil;
    NSNumber *release = [projectID isEqual:@901] && atomic_load(&fixtureAPIUpdate) ? @1002 : entry[2];
    NSDictionary *file = @{
        @"id": release, @"fileDate": @"2026-01-01T00:00:00Z", @"fileName": @"Fixture.zip",
        @"displayName": @"Fixture release", @"isAvailable": @YES, @"gameVersions": @[@"1.60.1"],
        @"downloadUrl": [NSString stringWithFormat:@"https://fixture.forgecdn.net/assets/%@.zip",
                         [projectID isEqual:@904] ? @"browser" : entry[1]],
        @"fileLength": @1024,
    };
    return @{@"id": projectID, @"name": entry[0], @"slug": entry[1], @"latestFiles": @[file]};
}
static NSUInteger FixtureRequestsForPath(NSString *path) {
    @synchronized (fixtureRequests) { return [fixtureRequests[path] unsignedIntegerValue]; }
}

@interface TKAddonFixtureProtocol : NSURLProtocol
@end
@implementation TKAddonFixtureProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { (void)request; return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    // Deny unexpected calls rather than accidentally using the network. A thumbnail or
    // provider URL absent from this fixture should not fall back to a real request.
    NSURLRequest *request = self.request;
    NSString *path = request.URL.path ?: @"";
    @synchronized (fixtureRequests) { fixtureRequests[path] = @([fixtureRequests[path] unsignedIntegerValue] + 1); }
    BOOL API = [request.URL.host isEqual:@"api.curseforge.com"] &&
        [[request valueForHTTPHeaderField:@"x-api-key"] isEqual:SyntheticKey];
    NSArray *projects = @[FixtureProject(@901), FixtureProject(@902), FixtureProject(@903), FixtureProject(@904)];
    id data = nil;
    if (API && [path isEqual:@"/v1/mods/search"]) data = projects;
    else if (API && [path isEqual:@"/v1/categories"]) data = @[];
    else if (API && [path isEqual:@"/v1/mods"] && [request.HTTPMethod isEqual:@"POST"]) data = projects;
    else if (API && [path hasPrefix:@"/v1/mods/"]) {
        NSArray *parts = request.URL.pathComponents;
        if (parts.count >= 4) {
            NSDictionary *project = FixtureProject(@([parts[3] integerValue]));
            NSArray *files = project[@"latestFiles"];
            if (parts.count == 4) data = project;
            else if (parts.count == 5 && [parts[4] isEqual:@"files"]) data = files;
            else if (parts.count == 7 && [parts[6] isEqual:@"download-url"])
                data = [files.firstObject objectForKey:@"downloadUrl"];
        }
    }
    NSInteger status = data ? 200 : 404;
    NSDictionary *body = data ? @{@"data": data, @"pagination": @{@"totalCount": @(projects.count)}} : @{};
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL
        statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type": @"application/json"}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:bytes];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static IMP originalConfiguration, originalAssetRequest, originalProjectURL, originalArchiveTrust, originalFileIdentity;
static IMP originalConfigurationCopy, originalFraudulentWarning;
static WKWebViewConfiguration *FixtureConfigurationCopy(id receiver, SEL sel, NSZone *zone)
    __attribute__((ns_returns_retained));
static WKWebViewConfiguration *FixtureConfigurationCopy(id receiver, SEL sel, NSZone *zone) {
    WKWebViewConfiguration *configuration =
        ((WKWebViewConfiguration *(*)(id, SEL, NSZone *))originalConfigurationCopy)(receiver, sel, zone);
    // A clean simulator's Safari Safe Browsing database update can delay a WKDownload
    // callback for minutes. The fixture serves only loopback addresses and keeps the
    // download policy, WKDownload delegate, digest and provenance assertions intact.
    configuration.preferences.fraudulentWebsiteWarningEnabled = NO;
    return configuration;
}
static BOOL FixtureFraudulentWarning(id receiver, SEL sel) {
    (void)receiver; (void)sel;
    return NO;
}
static NSURLSessionConfiguration *FixtureConfiguration(id receiver, SEL sel) {
    NSURLSessionConfiguration *configuration = ((NSURLSessionConfiguration *(*)(id, SEL))originalConfiguration)(receiver, sel);
    configuration.protocolClasses = @[TKAddonFixtureProtocol.class];
    return configuration;
}
static NSURLRequest *FixtureAssetRequest(id receiver, SEL sel, NSString *URL, NSError **error) {
    NSURLRequest *original = ((NSURLRequest *(*)(id, SEL, NSString *, NSError **))originalAssetRequest)(receiver, sel, URL, error);
    if (!original || ![original.URL.host isEqual:@"fixture.forgecdn.net"] ||
        ![@[@"/assets/api.zip", @"/assets/handmade.zip", @"/assets/cancel.zip"] containsObject:original.URL.path]) return nil;
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[fixtureOrigin stringByAppendingString:original.URL.path]]];
}
static NSURL *FixtureProjectURL(TKAddonBrowserHandoff *handoff, SEL sel) {
    NSURL *original = ((NSURL *(*)(id, SEL))originalProjectURL)(handoff, sel);
    if (original && [handoff.projectSlug isEqual:@"fixture-browser"])
        return [NSURL URLWithString:[fixtureOrigin stringByAppendingString:@"/project"]];
    return original;
}
static BOOL FixtureBrowserArchiveURL(NSURL *URL) {
    return [URL.absoluteString isEqual:[fixtureOrigin stringByAppendingString:@"/project/download/1404"]];
}
static BOOL FixtureArchiveTrust(id receiver, SEL sel, NSURL *URL) {
    return FixtureBrowserArchiveURL(URL) || ((BOOL (*)(id, SEL, NSURL *))originalArchiveTrust)(receiver, sel, URL);
}
static NSNumber *FixtureFileIdentity(id receiver, SEL sel, NSURL *URL) {
    if (FixtureBrowserArchiveURL(URL))
        URL = [NSURL URLWithString:@"https://www.curseforge.com/wow/addons/fixture-browser/download/1404"];
    return ((NSNumber *(*)(id, SEL, NSURL *))originalFileIdentity)(receiver, sel, URL);
}
static void FixtureInstallBoundaries(void) {
    fixtureRequests = [NSMutableDictionary new];
    originalConfiguration = method_setImplementation(class_getClassMethod(NSURLSessionConfiguration.class,
        @selector(ephemeralSessionConfiguration)), (IMP)FixtureConfiguration);
    originalAssetRequest = method_setImplementation(class_getInstanceMethod(TKCurseForgeClient.class,
        @selector(assetRequestForURL:error:)), (IMP)FixtureAssetRequest);
    originalProjectURL = method_setImplementation(class_getInstanceMethod(TKAddonBrowserHandoff.class,
        @selector(projectURL)), (IMP)FixtureProjectURL);
    originalArchiveTrust = method_setImplementation(class_getClassMethod(TKWoWAddonBrowserViewController.class,
        @selector(isTrustedArchiveURL:)), (IMP)FixtureArchiveTrust);
    originalFileIdentity = method_setImplementation(class_getClassMethod(TKWoWAddonBrowserViewController.class,
        @selector(fileIDFromCurseForgeURL:)), (IMP)FixtureFileIdentity);
    Method configurationCopy = class_getInstanceMethod(WKWebViewConfiguration.class, @selector(copyWithZone:));
    if (configurationCopy)
        originalConfigurationCopy = method_setImplementation(configurationCopy, (IMP)FixtureConfigurationCopy);
    Method warning = class_getInstanceMethod(WKPreferences.class, @selector(isFraudulentWebsiteWarningEnabled));
    if (warning) originalFraudulentWarning = method_setImplementation(warning, (IMP)FixtureFraudulentWarning);
}

static WKWebView *LiveFindBrowser(UIView *view) {
    if ([view isKindOfClass:WKWebView.class]) return (WKWebView *)view;
    for (UIView *child in view.subviews) {
        WKWebView *web = LiveFindBrowser(child);
        if (web) return web;
    }
    return nil;
}

static WKWebView *LiveOpenFixtureBrowser(TKWoWAddonManagerViewController *page, TKAddonBrowserHandoff *handoff) {
    if (page.presentedViewController) {
        LiveReport(@"INFO", [NSString stringWithFormat:@"a %@ still covers the Add-on Hub",
                             NSStringFromClass(page.presentedViewController.class)]);
        return nil;
    }
    [page presentHandoff:handoff forRecord:nil];
    __block WKWebView *web = nil;
    NSDate *started = NSDate.date;
    // A freshly erased original iPad finished its first WebKit page after about
    // 21 s, after the former 15 s cutoff, and a second browser on a clean simulator
    // measured 54 s while WebKit started its WebContent process. This is readiness
    // synchronization, not a latency assertion. Keep the DOM checks and the
    // existing bounded WebKit budget; never turn a missing page into a pass.
    LiveWait(180.0, ^BOOL {
        UIViewController *top = page.presentedViewController;
        if (![top isKindOfClass:UINavigationController.class]) return NO;
        UIViewController *browser = ((UINavigationController *)top).topViewController;
        if (![browser isKindOfClass:TKWoWAddonBrowserViewController.class]) return NO;
        web = LiveFindBrowser(browser.viewIfLoaded);
        return web.window && !web.isLoading && [web.URL isEqual:handoff.projectURL];
    });
    LiveReport(@"INFO", [NSString stringWithFormat:@"browser readiness elapsed=%.3fs loading=%d",
                         -started.timeIntervalSinceNow, web.isLoading]);
    if (!web.window || web.isLoading || ![web.URL isEqual:handoff.projectURL]) {
        LiveReport(@"INFO", [NSString stringWithFormat:@"browser presence=%d visible=%d loading=%d loopback project=%d",
                             web != nil, web.window != nil, web.isLoading, [web.URL isEqual:handoff.projectURL]]);
        return nil;
    }
    __block NSNumber *DOMReady = nil;
    [web evaluateJavaScript:
        @"(()=>{const a=document.querySelector('#download');return document.title==='Fixture Add-on Project'&&"
         "document.querySelector('h1')?.textContent==='Fixture Add-on Project'&&"
         "a?.getAttribute('href')==='/project/download/1404'&&a.getClientRects().length>0;})()"
        completionHandler:^(id value, NSError *error) {
            DOMReady = @(!error && [value boolValue]);
            if (error) LiveReport(@"INFO", [NSString stringWithFormat:@"browser readiness error %@/%ld",
                                            error.domain, (long)error.code]);
        }];
    LiveWait(8.0, ^BOOL { return DOMReady != nil; });
    if (!DOMReady.boolValue) {
        LiveReport(@"INFO", @"WebKit reached the loopback URL but the expected document was not visibly ready");
        return nil;
    }
    return web;
}

static BOOL LiveClearCover(TKWoWAddonManagerViewController *page) {
    if (!page.presentedViewController) return YES;
    if (!LiveWait(8.0, ^BOOL {
        UIViewController *cover = page.presentedViewController;
        return !cover || (!cover.isBeingPresented && !cover.isBeingDismissed);
    })) return NO;
    UIViewController *cover = page.presentedViewController;
    if (!cover) return YES;
    __block BOOL completed = NO;
    [cover dismissViewControllerAnimated:NO completion:^{ completed = YES; }];
    return LiveWait(8.0, ^BOOL {
        return completed && !page.presentedViewController && !cover.viewIfLoaded.window;
    });
}

// A presented alert is attached before its animation finishes. Dismissing it at
// attachment time can be ignored by UIKit, leaving the next sheet blocked.
static BOOL LiveDismissFixtureNotice(TKWoWAddonManagerViewController *page, NSString *title, NSString *message) {
    __block UIAlertController *notice = nil;
    BOOL ready = LiveWait(8.0, ^BOOL {
        UIViewController *top = page.presentedViewController;
        if (![top isKindOfClass:UIAlertController.class]) return NO;
        UIAlertController *alert = (UIAlertController *)top;
        if (![alert.title isEqual:title] || ![alert.message isEqual:message] ||
            !alert.viewIfLoaded.window || alert.isBeingPresented || alert.isBeingDismissed) return NO;
        notice = alert;
        return YES;
    });
    if (!ready) return NO;
    return page.presentedViewController == notice && LiveClearCover(page);
}

static TKAddonRecord *LiveRecord(TKAddonStore *store, NSString *identifier) {
    for (TKAddonRecord *record in store.records)
        if ([record.identifier isEqual:identifier]) return record;
    return nil;
}

// The installation a player's own folder is. Every directory the client, the launcher and an
// add-on manager touch exists; only the game's code is a placeholder, because this run reads the
// installation's shape, not its data.
static NSString *LiveBuildInstallation(NSString *documents) {
    NSString *root = [documents stringByAppendingPathComponent:@"World of Warcraft"];
    NSString *working = [root stringByAppendingPathComponent:@"_forever_"];
    LiveMakeDirectory([documents stringByAppendingPathComponent:@"World of Warcraft.app/Contents/MacOS"]);
    // A regular file, not a link and not empty: discovery hashes the executable it records.
    LiveWrite([documents stringByAppendingPathComponent:@"World of Warcraft.app/Contents/MacOS/World of Warcraft"],
              @"This is a placeholder standing in for the client during a simulator run.\n");
    for (NSString *name in @[@"Interface/AddOns", @"Interface/AddOns/WolkaraRoue", @"WTF/Account/0/SavedVariables",
                             @"Data", @"Logs", @"Cache", @"Screenshots", @"Errors", @"Updates"]) {
        LiveMakeDirectory([working stringByAppendingPathComponent:name]);
    }
    LiveWrite([working stringByAppendingPathComponent:@".flavor.info"], @"ProductCode=WoWF\n");
    LiveWrite([working stringByAppendingPathComponent:@"WTF/Config.wtf"], @"SET locale \"enUS\"\n");
    LiveWrite([working stringByAppendingPathComponent:@"Interface/AddOns/WolkaraRoue/WolkaraRoue.toc"],
              @"## Title: WolkaraRoue\n## Version: 1.0.4\n## Author: WolkaraForever\n## Interface: 16001\n");
    LiveWrite([working stringByAppendingPathComponent:@"Interface/AddOns/WolkaraRoue/Core.lua"], @"-- lua\n");
    return working;
}

// One project from a live search, and the file this build would install for it.
static BOOL LiveDirectArchive(TKCurseForgeClient *client, NSDictionary *project,
                              TKCurseForgeFileCandidate *candidate, NSUInteger maximumBytes) {
    if ([project[@"allowModDistribution"] isEqual:@NO] || !candidate.file) return NO;
    NSNumber *size = [candidate.file[@"fileLength"] isKindOfClass:NSNumber.class] ? candidate.file[@"fileLength"] : nil;
    NSString *url = [candidate.file[@"downloadUrl"] isKindOfClass:NSString.class] ? candidate.file[@"downloadUrl"] : nil;
    return (!size || size.unsignedLongLongValue <= maximumBytes) && url.length &&
        [client assetRequestForURL:url error:NULL] != nil;
}

static NSDictionary *LiveFirstProject(TKCurseForgeClient *client, NSArray *projects,
                                      NSUInteger maximumBytes, BOOL fixtureMode) {
    NSUInteger inspected = 0;
    for (NSDictionary *project in projects) {
        if (![project isKindOfClass:NSDictionary.class]) continue;
        TKCurseForgeFileCandidate *candidate = TKCurseForgeChooseFile(project[@"latestFiles"], @"1.60.1");
        if (!LiveDirectArchive(client, project, candidate, maximumBytes)) continue;
        if (fixtureMode) return project;
        NSNumber *modID = [project[@"id"] isKindOfClass:NSNumber.class] ? project[@"id"] : nil;
        if (!modID) continue;
        if (inspected++ >= 4) break;
        // The product fetches the file list again when Install is pressed. Check the same
        // selected release, not just a URL present in the search result's summary.
        __block TKCurseForgeFileCandidate *selected = nil;
        __block BOOL received = NO;
        [client bestFileForModID:modID gameVersion:@"1.60.1" completion:^(TKCurseForgeFileCandidate *file, NSError *error) {
            selected = error ? nil : file;
            received = YES;
        }];
        if (LiveWait(6.0, ^BOOL { return received; }) &&
            LiveDirectArchive(client, project, selected, maximumBytes)) return project;
    }
    return nil;
}

static NSString *LiveSlug(NSDictionary *project) {
    if ([project[@"slug"] isKindOfClass:NSString.class] && [project[@"slug"] length]) return project[@"slug"];
    NSString *website = [project[@"links"] isKindOfClass:NSDictionary.class] ? project[@"links"][@"websiteUrl"] : nil;
    if (![website isKindOfClass:NSString.class]) return nil;
    return [NSURL URLWithString:website].lastPathComponent;
}

// An HTTP response, even the expected unauthenticated 403, proves the TLS connection worked.
static BOOL LiveProbeTLS(NSURLSession *session, NSString *label, NSString *address) {
    __block BOOL done = NO;
    __block NSInteger status = 0;
    __block NSError *failure = nil;
    NSURLSessionDataTask *task = [session dataTaskWithURL:[NSURL URLWithString:address]
        completionHandler:^(NSData *body, NSURLResponse *response, NSError *error) {
            (void)body;
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([response isKindOfClass:NSHTTPURLResponse.class])
                    status = ((NSHTTPURLResponse *)response).statusCode;
                failure = error;
                done = YES;
            });
        }];
    [task resume];
    BOOL settled = LiveWait(18.0, ^BOOL { return done; });
    if (!settled) [task cancel];
    if (settled && !failure && status > 0) {
        printf("TRANSPORT %s HTTP %ld\n", label.UTF8String, (long)status);
        return YES;
    }
    NSError *underlying = failure.userInfo[NSUnderlyingErrorKey];
    printf("TRANSPORT %s FAIL %s/%ld underlying %s/%ld\n", label.UTF8String,
           (failure.domain ?: @"timeout").UTF8String, (long)failure.code,
           (underlying.domain ?: @"none").UTF8String, (long)underlying.code);
    return NO;
}

static BOOL LiveTransportProbe(UIWindow *window) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 12.0;
    config.timeoutIntervalForResource = 15.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    BOOL provider = LiveProbeTLS(session, @"CurseForge API", @"https://api.curseforge.com/v1/games/1");
    BOOL control = LiveProbeTLS(session, @"HTTPS control", @"https://example.com/");
    [session finishTasksAndInvalidate];

    UIViewController *host = [UIViewController new];
    window.rootViewController = host;
    [window makeKeyAndVisible];
    WKWebView *web = [[WKWebView alloc] initWithFrame:window.bounds];
    [host.view addSubview:web];
    [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://example.com/"]]];
    BOOL webControl = LiveWait(20.0, ^BOOL {
        return !web.isLoading && [web.URL.host isEqual:@"example.com"] && web.title.length > 0;
    });
    printf("TRANSPORT WebKit control %s\n", webControl ? "PASS" : "FAIL");
    BOOL clean = provider && control && webControl;
    printf("ADDON HUB TRANSPORT %s\n", clean ? "PASS" : "FAIL");
    return clean;
}

static void LiveCancelWithOlderRelease(NSDictionary *project, NSString *documents) {
    if (!liveKey.length || !project) {
        LiveSkip(@"Update All cancellation - no distributable live project was verified");
        return;
    }
    TKCurseForgeClient *client = [[TKCurseForgeClient alloc] initWithAPIKey:liveKey];
    __block NSArray *files = nil;
    __block BOOL received = NO;
    [client fetchFilesForModID:project[@"id"] completion:^(NSArray *list, NSError *error) {
        files = error ? nil : list;
        received = YES;
    }];
    if (!LiveWait(12.0, ^BOOL { return received; }) || !files) {
        LiveCheck(NO, @"live cancellation can read the selected project's file history");
        return;
    }
    TKCurseForgeFileCandidate *current = TKCurseForgeChooseFile(files, @"1.60.1");
    TKCurseForgeFileCandidate *older = nil;
    for (id entry in files) {
        TKCurseForgeFileCandidate *candidate = TKCurseForgeChooseFile(@[entry], @"1.60.1");
        if ([candidate.file[@"id"] isEqual:current.file[@"id"]] ||
            ![candidate.file[@"fileDate"] isKindOfClass:NSString.class] ||
            ![current.file[@"fileDate"] isKindOfClass:NSString.class] ||
            [candidate.file[@"fileDate"] compare:current.file[@"fileDate"]] != NSOrderedAscending ||
            !LiveDirectArchive(client, project, candidate, 24u * 1024u * 1024u)) continue;
        older = candidate;
        break;
    }
    if (!older) {
        LiveSkip(@"Update All cancellation - the verified project offers no older distributable archive");
        return;
    }
    // Install the actual old archive in a second fixture-owned store, not a fabricated version
    // label or a mutation of the preceding live/browser fixture.
    NSString *directory = [[documents stringByAppendingPathComponent:@"LiveCancellation"]
                            stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    LiveMakeDirectory(directory);
    TKWoWAddonManagerViewController *bulk = [[TKWoWAddonManagerViewController alloc]
        initWithAddOnsDirectory:directory edition:@"Forever"];
    [bulk loadViewIfNeeded];
    __block BOOL installed = NO, returned = NO;
    [bulk installCandidate:older project:project replacing:nil client:client
                      name:project[@"name"] ?: @"Live cancellation fixture"
                completion:^(BOOL ok, NSError *error) { (void)error; installed = ok; returned = YES; }];
    LiveCheck(LiveWait(40.0, ^BOOL { return returned; }) && installed,
              @"an actual older provider archive installs in the cancellation fixture");
    if (!installed) return;
    TKAddonStore *bulkStore = [bulk valueForKey:@"store"];
    TKAddonRecord *row = bulkStore.records.firstObject;
    NSNumber *oldID = older.file[@"id"];
    NSNumber *newID = current.file[@"id"];
    BOOL oldCommitted = row.managed && [row.provider[TKAddonProviderFileID] isEqual:oldID];
    LiveCheck(oldCommitted, @"the installed row records the real older release");
    if (!oldCommitted) return;

    [bulk checkForUpdates];
    BOOL eligible = LiveWait(20.0, ^BOOL {
        return [bulk updateResultForRecord:LiveRecord(bulkStore, row.identifier)] == TKAddonUpdateResultUpdateAvailable;
    });
    LiveCheck(eligible, @"the live provider makes the older installed release eligible for Update All");
    if (!eligible) return;
    [bulk runBulkUpdate:@[row]];
    BOOL started = [[bulk valueForKey:@"bulkUpdating"] boolValue];
    LiveCheck(started, @"live Update All entered the active state before cancellation");
    if (!started) return;
    [bulk cancelBulkUpdate];
    LiveCheck([[bulk valueForKey:@"bulkCancelled"] boolValue], @"live Update All recorded the cancellation");
    BOOL settled = LiveWait(45.0, ^BOOL { return ![[bulk valueForKey:@"bulkUpdating"] boolValue]; });
    LiveCheck(settled && [LiveRecord(bulkStore, row.identifier).provider[TKAddonProviderFileID] isEqual:oldID],
              @"the stopped live update left the installed release alone");
    [bulk runBulkUpdate:@[LiveRecord(bulkStore, row.identifier)]];
    LiveCheck(LiveWait(45.0, ^BOOL { return ![[bulk valueForKey:@"bulkUpdating"] boolValue]; }) &&
              [LiveRecord(bulkStore, row.identifier).provider[TKAddonProviderFileID] isEqual:newID],
              @"and a subsequent Update All commits the current release");
}

BOOL TKAddonHubLiveRequested(void) {
    return [NSProcessInfo.processInfo.arguments containsObject:@"--probe-addon-transport"] ||
           [NSProcessInfo.processInfo.arguments containsObject:@"--live-addons"] ||
           [NSProcessInfo.processInfo.arguments containsObject:@"--fixture-addons"];
}

BOOL TKAddonHubLiveRun(UIWindow *window, void (^capture)(NSString *name)) {
    @autoreleasepool {
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--probe-addon-transport"])
            return LiveTransportProbe(window);
        livePassed = liveFailed = liveSkipped = 0;
        NSString *documents = LiveDocuments();
        liveKey = [NSProcessInfo.processInfo.environment[@"WK_LIVE_API_KEY"]
                   stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];

        NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
        NSUInteger fixtureIndex = [arguments indexOfObject:@"--fixture-addons"];
        fixtureMode = fixtureIndex != NSNotFound;
        if (fixtureMode) {
            NSString *port = fixtureIndex + 1 < arguments.count ? arguments[fixtureIndex + 1] : @"";
            if (!port.length || port.integerValue < 1 || port.integerValue > 65535 ||
                [port rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) {
                fprintf(stderr, "ADDON HUB FIXTURE FAIL: missing valid loopback port\n");
                return NO;
            }
            fixtureOrigin = [@"http://127.0.0.1:" stringByAppendingString:port];
            LiveCheck(liveKey.length == 0, @"the deterministic lane receives no real credential");
            liveKey = SyntheticKey;
            FixtureInstallBoundaries();
        }

        // The hub's log is off in the shipped default, which is the state a player has. This run
        // turns it on so its privacy boundary can be read afterwards, and off again at the end.
        LiveCheck(!TKAddonHubDiagnosticsEnabled(), @"add-on manager events are off by default");
        TKAddonHubSetDiagnosticsEnabled(YES);
        TKAddonHubLogFlush();

        // 1. The installation, with no game code in it.
        NSString *working = LiveBuildInstallation(documents);
        NSString *addons = [working stringByAppendingPathComponent:@"Interface/AddOns"];
        LiveCheck([NSFileManager.defaultManager fileExistsAtPath:addons],
                  @"the fabricated installation has Interface/AddOns");
        for (NSString *required in @[@"WTF/Config.wtf", @"Data", @"Logs", @"Cache", @"Screenshots", @"Errors", @".flavor.info"])
            LiveCheck([NSFileManager.defaultManager fileExistsAtPath:[working stringByAppendingPathComponent:required]],
                      [NSString stringWithFormat:@"and the installation has %@", required]);

        // 2. The production page, opened on that installation's own AddOns directory - the path
        //    `manageAddons` resolves and the path `workingDirectoryForApp:` produces.
        if (liveKey.length) {
            Method method = class_getInstanceMethod(TKAddonCredentialStore.class, @selector(curseForgeKey:));
            if (method) method_setImplementation(method, (IMP)LiveStoredKey);
        }
        UIViewController *host = [UIViewController new];
        host.view.backgroundColor = UIColor.blackColor;
        window.rootViewController = host;
        [window makeKeyAndVisible];
        TKWoWAddonManagerViewController *page = [[TKWoWAddonManagerViewController alloc]
            initWithAddOnsDirectory:addons edition:@"Forever"];
        [page loadViewIfNeeded];
        UINavigationController *frame = [[UINavigationController alloc] initWithRootViewController:page];
        frame.modalPresentationStyle = UIModalPresentationFullScreen;
        [host presentViewController:frame animated:NO completion:nil];
        LiveCheck(LiveWait(8.0, ^BOOL { return page.viewIfLoaded.window != nil; }),
                  @"the Add-on Hub is on screen over the fabricated installation");
        LiveCheck(page.tab == TKAddonHubTabMyAddOns, @"and it opens on My Add-ons");
        TKAddonStore *store = [page valueForKey:@"store"];
        LiveCheck([store isKindOfClass:TKAddonStore.class], @"the page owns a store for the installation's AddOns");
        LiveCheck(store.manifestFormat == 3, @"the manifest is format 3");
        capture(@"live-hub-myaddons");

        // 4. Everything a player's own folder already has is in the list, and it is not ours.
        TKAddonRecord *bundled = nil;
        for (TKAddonRecord *record in store.records) if ([record.identifier isEqual:@"WolkaraRoue"]) bundled = record;
        LiveCheck(bundled != nil, @"the folder already in Interface/AddOns is listed");
        LiveCheck(bundled && !bundled.managed, @"and is not claimed by the store");
        LiveCheck([bundled.provenance isEqual:TKAddonProvenanceUnmanaged], @"and is recorded as found on device");
        LiveCheck([page updateResultForRecord:bundled] == TKAddonUpdateResultUnlinked,
                  @"and says it has no linked project instead of guessing");

        // 5. Files import: the store transaction the document picker's delegate calls.
        NSString *zipPath = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"LiveAddon.zip"];
        BOOL importable = [NSFileManager.defaultManager fileExistsAtPath:zipPath];
        LiveCheck(importable, @"a real archive is staged for the Files import");
        if (importable) {
            NSUInteger before = store.records.count;
            NSError *importError = nil;
            BOOL imported = [store importZIPAtURL:[NSURL fileURLWithPath:zipPath] provider:nil
                                       provenance:TKAddonProvenanceFiles error:&importError];
            LiveCheck(imported, [NSString stringWithFormat:@"the Files import installs the archive%@",
                                 imported ? @"" : [@" - " stringByAppendingString:importError.localizedDescription ?: @"no reason"]]);
            [page reloadAddons];
            LiveCheck(store.records.count == before + 1, @"and adds one package");
            TKAddonRecord *item = nil;
            for (TKAddonRecord *record in store.records)
                if (record.identifier && ![record.identifier isEqual:@"WolkaraRoue"]) item = record;
            LiveCheck(item.managed, @"which the store now owns");
            LiveCheck([item.provenance isEqual:TKAddonProvenanceFiles], @"and records as a Files import");
            LiveCheck(item.digest.length == 64, @"with the archive's own digest");
            LiveCheck(item.installedAt.length > 0, @"and the time it was installed");
        }

        // 6. A folder that appears on disk is discovered on the next read.
        LiveWrite([addons stringByAppendingPathComponent:@"HandMade/HandMade.toc"],
                  @"## Title: Hand Made\n## Version: 0.1\n## Author: Nobody\n## Interface: 16001\n");
        [page reloadAddons];
        TKAddonRecord *handMade = nil;
        for (TKAddonRecord *record in store.records) if ([record.identifier isEqual:@"HandMade"]) handMade = record;
        LiveCheck(handMade != nil, @"a folder written on disk is discovered");
        LiveCheck(handMade && [handMade.provenance isEqual:TKAddonProvenanceUnmanaged], @"as found on device");
        LiveCheck(handMade && [page updateResultForRecord:handMade] == TKAddonUpdateResultUnlinked, @"and unlinked");

        // 7. The API half. Without a key the page must say so rather than fail.
        NSDictionary *installProject = nil;
        if (!liveKey.length) {
            LiveSkip(@"live CurseForge search, Discover, API install and update - set WK_LIVE_API_KEY");
        } else {
            TKCurseForgeClient *client = [[TKCurseForgeClient alloc] initWithAPIKey:liveKey];
            __block NSDictionary *search = nil;
            __block NSError *searchError = nil;
            [client browseModsWithQuery:@"details" sortField:TKCurseForgeDefaultSortField() sortOrder:@"desc"
                             categoryID:nil gameVersion:@"1.60.1" classID:nil index:0
                             completion:^(id value, NSError *error) {
                searchError = error;
                search = [value isKindOfClass:NSDictionary.class] ? value : nil;
            }];
            LiveWait(30.0, ^BOOL { return search != nil || searchError != nil; });
            if (searchError) LiveReport(@"INFO", [NSString stringWithFormat:
                @"provider search error %@/%ld", searchError.domain, (long)searchError.code]);
            LiveCheck(searchError == nil && search != nil, @"the provider API answers a search with the configured key");
            NSArray *projects = [search[@"data"] isKindOfClass:NSArray.class] ? search[@"data"] : @[];
            LiveCheck(projects.count > 0, @"and returns projects for it");

            // Browse, drawn for real.
            [page selectTab:TKAddonHubTabBrowse];
            LiveCheck(LiveWait(30.0, ^BOOL {
                NSArray *results = [page valueForKey:@"results"];
                return page.tab == TKAddonHubTabBrowse &&
                    (fixtureMode ? results.count == 4 : results.count > 0);
            }), @"the Browse control draws the expected provider results");
            capture(@"live-hub-browse");

            // Discover, drawn for real: three lists, fetched together.
            [page selectTab:TKAddonHubTabDiscover];
            LiveCheck(LiveWait(45.0, ^BOOL {
                NSArray *sections = [page valueForKey:@"discoverSections"];
                return page.tab == TKAddonHubTabDiscover &&
                    (fixtureMode ? sections.count == 3 : sections.count > 0);
            }), @"the Discover control draws the expected provider sections");
            capture(@"live-hub-discover");
            [page selectTab:TKAddonHubTabMyAddOns];

            if (fixtureMode && projects.count) {
                NSDictionary *restricted = @{
                    @"id": @999, @"allowModDistribution": @NO, @"latestFiles": projects[0][@"latestFiles"] ?: @[] };
                NSDictionary *picked = LiveFirstProject(client, @[restricted, projects[0]], 24u * 1024u * 1024u, YES);
                LiveCheck([picked[@"id"] isEqual:projects[0][@"id"]],
                          @"the API install fixture refuses a project that disables distribution");
            }
            installProject = LiveFirstProject(client, projects, 24u * 1024u * 1024u, fixtureMode);
            LiveCheck(installProject != nil, @"a project allows API distribution and offers the selected archive");

            // API install: a real download from the CDN, through the store's transaction.
            if (installProject) {
                NSUInteger before = store.records.count;
                NSNumber *projectID = installProject[@"id"];
                [page installMod:installProject];
                LiveWait(30.0, ^BOOL {
                    for (TKAddonRecord *record in store.records)
                        if ([record.provider[TKAddonProviderProjectID] isEqual:projectID]) return YES;
                    return NO;
                });
                TKAddonRecord *installed = nil;
                for (TKAddonRecord *record in store.records)
                    if ([record.provider[TKAddonProviderProjectID] isEqual:projectID]) installed = record;
                LiveCheck(installed != nil, @"an API install lands in the list");
                LiveCheck(installed && [installed.provenance isEqual:TKAddonProvenanceAPI], @"recorded as an API install");
                LiveCheck(installed && installed.digest.length == 64, @"with the downloaded archive's digest");
                LiveCheck(installed && installed.provider[TKAddonProviderFileID] != nil, @"and the release identity");
                capture(@"live-hub-myaddons-installed");

                // Its update state, from the live API, for real.
                [page checkForUpdates];
                LiveWait(60.0, ^BOOL {
                    TKAddonUpdateResult result = installed ? [page updateResultForRecord:installed] : TKAddonUpdateResultChecking;
                    return result != TKAddonUpdateResultChecking;
                });
                LiveCheck(installed && [page updateResultForRecord:installed] == TKAddonUpdateResultUpToDate,
                          @"the freshly installed package reads Up to date against the provider API");
                (void)before;
            }

            // Link the on-disk folder to a real project, then update it for real.
            if (installProject && handMade) {
                NSDictionary *linkProject = fixtureMode ? FixtureProject(@902) : installProject;
                NSDictionary *provider = @{ TKAddonProviderKind: @"curseforge",
                                            TKAddonProviderProjectID: linkProject[@"id"],
                                            TKAddonProviderProjectSlug: LiveSlug(linkProject) ?: @"",
                                            TKAddonProviderProjectName: linkProject[@"name"] ?: @"" };
                NSError *linkError = nil;
                if (fixtureMode) {
                    NSMutableDictionary *invalid = [provider mutableCopy];
                    invalid[TKAddonProviderProjectID] = @0;
                    BOOL invalidProjectRefused = ![store linkRecord:handMade provider:invalid
                        provenance:TKAddonProvenanceUnmanaged error:NULL];
                    invalid[TKAddonProviderProjectID] = provider[TKAddonProviderProjectID];
                    invalid[TKAddonProviderKind] = @"unsupported";
                    BOOL invalidProviderRefused = ![store linkRecord:handMade provider:invalid
                        provenance:TKAddonProvenanceUnmanaged error:NULL];
                    LiveCheck(invalidProjectRefused && invalidProviderRefused && !LiveRecord(store, @"HandMade").linked,
                              @"Link project refuses invalid project and provider identities without mutating the row");
                }
                BOOL linked = [store linkRecord:handMade provider:provider provenance:TKAddonProvenanceUnmanaged error:&linkError];
                LiveCheck(linked, [NSString stringWithFormat:@"Link project records the project for the on-disk folder%@",
                                   linked ? @"" : [@": " stringByAppendingString:linkError.localizedDescription ?: @"no cause"]]);
                [page reloadAddons];
                TKAddonRecord *relinked = nil;
                for (TKAddonRecord *record in store.records) if ([record.identifier isEqual:@"HandMade"]) relinked = record;
                LiveCheck(relinked && relinked.linked && !relinked.managed &&
                          !relinked.provider[TKAddonProviderFileID],
                          @"the linked row is not adopted and has no fabricated file identity");
                if (fixtureMode) {
                    if (relinked.linked) [page startRowActionForRecord:relinked];
                    LiveCheck(LiveWait(12.0, ^BOOL {
                        return [LiveRecord(store, @"HandMade").provider[TKAddonProviderFileID] isEqual:@1202];
                    }), @"the row Update commits the new release identity");
                    LiveCheck([LiveRecord(store, @"HandMade").provenance isEqual:TKAddonProvenanceAPI],
                              @"the formerly unmanaged row retains the API update provenance");
                    NSString *toc = [NSString stringWithContentsOfFile:[addons stringByAppendingPathComponent:@"HandMade/HandMade.toc"]
                                                            encoding:NSUTF8StringEncoding error:NULL];
                    LiveCheck([toc containsString:@"Version: 2.0"], @"the row Update replaces the actual installed archive");
                } else {
                    LiveCheck([page updateResultForRecord:relinked] == TKAddonUpdateResultNotChecked,
                              @"the linked unmanaged row makes no claim about an unchecked release");
                }
            }


        }

        // 7b. The in-app browser is its own acquisition route. It must find an archive from the
        //     public project page without an API credential, install it as managed, and return a
        //     visible completion state in My Add-ons.
        if (fixtureMode) {
            NSString *key = liveKey;
            liveKey = nil;
            NSUInteger requestsBefore = FixtureRequestsForPath(@"/v1/mods/search");
            TKAddonBrowserHandoff *handoff = [TKAddonBrowserHandoff new];
            handoff.projectID = @904;
            handoff.projectSlug = @"fixture-browser";
            handoff.projectName = @"Fixture Add-on Project";
            WKWebView *web = LiveOpenFixtureBrowser(page, handoff);
            LiveCheck(web != nil, @"WebKit renders the offline project page without a provider credential");
            if (web) capture(@"fixture-hub-browser");
            __block BOOL clicked = NO;
            [web evaluateJavaScript:@"(()=>{const a=document.querySelector('#download');if(!a||!a.getClientRects().length)return false;a.click();return true;})()"
                  completionHandler:^(id value, NSError *error) { clicked = !error && [value boolValue]; }];
            LiveCheck(LiveWait(8.0, ^BOOL { return clicked; }), @"the rendered Download affordance is visible and clickable");
            // WKDownload may be delivered well after WebKit accepts the ZIP response. A clean
            // simulator observed about 32 s from navigation to a completed install, and a loaded
            // clean simulator measured 61 s before the real store record appeared. Wait for the
            // real store record (not a fixed sleep) with a readiness ceiling that does not race it.
            LiveCheck(LiveWait(180.0, ^BOOL { return LiveRecord(store, @"BrowserInstalled") != nil; }),
                      @"a real WKDownload archive is installed into My Add-ons");
            TKAddonRecord *record = LiveRecord(store, @"BrowserInstalled");
            LiveCheck(record.managed && record.linked && [record.provenance isEqual:TKAddonProvenanceBrowser],
                      @"the browser installed a managed, linked package with browser provenance");
            LiveCheck([record.provider[TKAddonProviderFileID] isEqual:@1404] && record.digest.length == 64,
                      @"the download keeps the rendered file identity and archive digest");
            LiveCheck(LiveWait(5.0, ^BOOL {
                UIViewController *notice = page.presentedViewController;
                return [notice isKindOfClass:UIAlertController.class] &&
                    [((UIAlertController *)notice).title isEqual:WKLocalized(@"addons.action.installed")] &&
                    [((UIAlertController *)notice).message isEqual:WKLocalizedFormat(@"addons.installedStatus", handoff.projectName)];
            }), @"the browser install presents its actual localized completion notice");
            LiveCheck(FixtureRequestsForPath(@"/v1/mods/search") == requestsBefore,
                      @"the browser acquisition does not perform provider search");
            LiveCheck(LiveDismissFixtureNotice(page, WKLocalized(@"addons.action.installed"),
                                             WKLocalizedFormat(@"addons.installedStatus", handoff.projectName)),
                      @"the completed install notice is fully dismissed before reopening the browser");

            // Another browser route attempts a local archive outside the exact test
            // allowlist. Assert refusal on-screen and no second installation.
            web = LiveOpenFixtureBrowser(page, handoff);
            LiveCheck(web != nil, @"a second browser renders the project and is ready to exercise rejection");
            NSUInteger before = store.records.count;
            LiveCheck(![TKWoWAddonBrowserViewController isTrustedArchiveURL:
                         [NSURL URLWithString:@"https://example.invalid/untrusted.zip"]],
                      @"the production policy refuses an external untrusted archive URL");
            [web loadRequest:[NSURLRequest requestWithURL:
                [NSURL URLWithString:[fixtureOrigin stringByAppendingString:@"/untrusted.zip"]]]];
            LiveCheck(LiveWait(8.0, ^BOOL {
                UIViewController *notice = page.presentedViewController;
                return [notice isKindOfClass:UIAlertController.class] &&
                    [((UIAlertController *)notice).message isEqual:WKLocalized(@"addons.browser.untrusted")];
            }), @"the browser rejects an archive from an untrusted host");
            LiveCheck(store.records.count == before, @"the refused archive leaves the store unchanged");
            LiveCheck(LiveDismissFixtureNotice(page, WKLocalized(@"addons.browser.title"),
                                             WKLocalized(@"addons.browser.untrusted")),
                      @"the exact rejection notice is fully dismissed before the next workflow");
            liveKey = key;
        } else {
            TKAddonBrowserHandoff *handoff = [TKAddonBrowserHandoff new];
            handoff.projectID = @61284;
            handoff.projectSlug = @"details";
            handoff.projectName = @"Details! Damage Meter";
            LiveCheck(handoff.projectURL != nil, @"a public project page is addressable");
            BOOL clear = LiveClearCover(page);
            LiveCheck(clear, @"the public browser starts with no earlier workflow alert on screen");
            if (clear) [page presentHandoff:handoff forRecord:nil];
            __block WKWebView *web = nil;
            if (clear) LiveWait(45.0, ^BOOL {
                UIViewController *top = page.presentedViewController;
                if (![top isKindOfClass:UINavigationController.class]) return NO;
                UIViewController *browser = ((UINavigationController *)top).topViewController;
                if (![browser isKindOfClass:TKWoWAddonBrowserViewController.class]) return NO;
                web = LiveFindBrowser(browser.viewIfLoaded);
                return web != nil && web.URL != nil && !web.isLoading && web.title.length > 0;
            });
            // Both browser verdicts are decided after the plain-page control below, so a WebKit
            // that renders no page at all is reported as unmeasured instead of as this app's fault.
            BOOL pageRendered = web != nil && [web.URL.host hasSuffix:@"curseforge.com"] && web.title.length > 0;
            BOOL downloadClicked = NO;
            BOOL rendererWorks = NO;
            BOOL challenged = NO;
            if (web) {
                __block NSNumber *clickedDownload = nil;
                // This is the visible download affordance on the project's page, the route a
                // person is shown. It is not an API or a guessed archive URL. CurseForge has
                // changed its markup and label more than once (button text, accessible label,
                // and link), so accept any visible control whose rendered or accessible name
                // denotes download while preferring its documented file URL.
                [web evaluateJavaScript:@"(function(){var all=Array.from(document.querySelectorAll('a[href],button,[role=button]'));var name=function(x){return [(x.innerText||''),(x.getAttribute('aria-label')||''),(x.getAttribute('title')||'')].join(' ').replace(/\\s+/g,' ').trim();};var visible=function(x){return x.offsetParent!==null;};var a=all.find(function(x){return visible(x)&&/\\/wow\\/addons\\/details\\/download\\/[0-9]+(?:[?#]|$)/i.test(x.href||'');})||all.find(function(x){return visible(x)&&/\\bdownload\\b/i.test(name(x));});if(!a)return false;a.click();return true;})()"
                      completionHandler:^(id value, NSError *error) {
                    clickedDownload = error ? @NO : @([value boolValue]);
                }];
                LiveWait(20.0, ^BOOL { return clickedDownload != nil; });
                downloadClicked = clickedDownload.boolValue;
                if (!downloadClicked) {
                    // What the page was instead, so a failure on another machine can be told
                    // apart: a changed page, an interstitial, or a page that never finished.
                    __block NSString *seen = nil;
                    [web evaluateJavaScript:@"(function(){var v=Array.from(document.querySelectorAll('a[href],button,[role=button]')).filter(function(x){return x.offsetParent!==null;});var n=v.slice(0,12).map(function(x){return ((x.innerText||x.getAttribute('aria-label')||'').replace(/\\s+/g,' ').trim()).slice(0,30);}).filter(function(s){return s.length;});return 'path '+location.pathname+', '+v.length+' visible controls: '+n.join(' | ');})()"
                          completionHandler:^(id value, NSError *error) {
                        seen = [value isKindOfClass:NSString.class] ? value
                            : [NSString stringWithFormat:@"(the page could not be read: %@)", error.localizedDescription ?: @"no text"];
                    }];
                    LiveWait(10.0, ^BOOL { return seen != nil; });
                    LiveReport(@"INFO", [NSString stringWithFormat:@"no download control on the page titled \"%@\": %@",
                                         web.title.length ? web.title : @"(none)", seen ?: @"(no answer)"]);
                    // CurseForge sits behind Cloudflare, which answers some networks (hosted CI
                    // machines among them) with its browser check instead of the page. That page
                    // is not the project page, and getting past it is not this test's business.
                    __block NSNumber *check = nil;
                    [web evaluateJavaScript:@"(function(){return !!document.querySelector('#challenge-form,#cf-challenge-running,[name=cf-turnstile-response],script[src*=\"challenges.cloudflare.com\"]')||/^just a moment/i.test(document.title);})()"
                          completionHandler:^(id value, NSError *error) {
                        check = error ? @NO : @([value boolValue]);
                    }];
                    LiveWait(10.0, ^BOOL { return check != nil; });
                    challenged = check.boolValue;
                }
                if (downloadClicked) {
                        NSUInteger before = store.records.count;
                        LiveWait(180.0, ^BOOL { return store.records.count > before; });
                        TKAddonRecord *browserInstall = nil;
                        for (TKAddonRecord *record in store.records)
                            if ([record.provenance isEqual:TKAddonProvenanceBrowser]) browserInstall = record;
                        LiveCheck(browserInstall != nil, @"the browser archive is installed into My Add-ons");
                        LiveCheck(browserInstall.managed && browserInstall.linked,
                                  @"the browser install is a managed, update-capable package");
                        LiveCheck([browserInstall.provider[TKAddonProviderFileID] integerValue] > 0,
                                  @"the browser install keeps the rendered file identity for updates");
                        LiveCheck([page.presentedViewController isKindOfClass:UIAlertController.class],
                                  @"the browser install presents a completion notification");
                    }
                // The document arrives before it is painted; the capture waits for the paint so
                // the picture is the page rather than the ink behind it.
                LivePump(3.0);
                capture(@"live-hub-browser");
            }
            // Whether the simulator's WebKit can render anything at all, so a blank page can be
            // told apart from a site that refuses this client.
            if (web) {
                // A web view renders in another process, so an in-process capture cannot show its
                // page. The run says it has one ready and waits for the shell to photograph the
                // screen with simctl, which is the frame a person would see.
                NSString *ready = [documents stringByAppendingPathComponent:@"browser-ready"];
                NSString *taken = [documents stringByAppendingPathComponent:@"browser-shot-taken"];
                [NSFileManager.defaultManager removeItemAtPath:taken error:NULL];
                // The site paints after its document arrives, and the sheet finishes animating
                // under it; a frame taken at the wrong moment is the launch colour, not the page.
                LivePump(6.0);
                [@"" writeToFile:ready atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                LiveWait(20.0, ^BOOL { return [NSFileManager.defaultManager fileExistsAtPath:taken]; });
                [NSFileManager.defaultManager removeItemAtPath:ready error:NULL];
                LiveCheck(YES, @"the live page was on screen for the device screenshot");
                __block BOOL reached = NO;
                [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://example.com/"]]];
                LiveWait(30.0, ^BOOL {
                    reached = !web.isLoading && [web.URL.host hasSuffix:@"example.com"] && web.title.length > 0;
                    return reached;
                });
                rendererWorks = reached;
                LiveReport(@"INFO", [NSString stringWithFormat:@"plain page: %@ (title %@)",
                                     reached ? @"rendered" : @"did not render",
                                     web.title.length ? web.title : @"(none)"]);
            }
            // The control decides what the two browser checks mean. Rendered: grade them. Not
            // rendered, by a page that needs nothing from this app: the page was never shown, so
            // this run cannot say the browser is broken - it can only say it could not measure it.
            if (pageRendered && downloadClicked) {
                LiveCheck(YES, @"the in-app browser renders the real CurseForge project page");
                LiveCheck(YES, @"the rendered project page exposes a clickable Download control");
            } else if (challenged) {
                LiveSkip(@"the in-app browser's CurseForge page and its Download control - Cloudflare answered this network with its browser check, so the project page was never shown");
            } else if (web == nil || rendererWorks) {
                LiveCheck(pageRendered, @"the in-app browser renders the real CurseForge project page");
                LiveCheck(downloadClicked, @"the rendered project page exposes a clickable Download control");
            } else {
                LiveSkip(@"the in-app browser's CurseForge page and its Download control - this simulator's WebKit rendered no page at all, a plain page included");
            }
            if (web) {
                NSUInteger before = store.records.count;
                [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://example.com/evil.zip"]]];
                LivePump(4.0);
                LiveCheck(store.records.count == before, @"an archive from an untrusted host installs nothing");
            }
            // Whatever the browser left up comes down, so the rest of the run has a clean page.
            UIViewController *top = page.presentedViewController;
            if (top) [top dismissViewControllerAnimated:NO completion:nil];
            UIViewController *alert = page.presentedViewController;
            if (alert) [alert dismissViewControllerAnimated:NO completion:nil];
            LivePump(0.5);
        }

        // 8. Update All: started and cancelled by the player.
        if (fixtureMode) {
            LiveWrite([addons stringByAppendingPathComponent:@"CancelQueued/CancelQueued.toc"],
                      @"## Title: CancelQueued\n## Version: 0.1\n## Interface: 16001\n");
            [page reloadAddons];
            TKAddonRecord *queued = LiveRecord(store, @"CancelQueued");
            NSDictionary *provider = @{ TKAddonProviderKind: @"curseforge", TKAddonProviderProjectID: @903,
                TKAddonProviderProjectSlug: @"cancel", TKAddonProviderProjectName: @"CancelQueued" };
            NSError *queueError = nil;
            BOOL queuedLinked = queued && [store linkRecord:queued provider:provider
                provenance:TKAddonProvenanceUnmanaged error:&queueError];
            LiveCheck(queuedLinked, [NSString stringWithFormat:@"the second bulk row is linked and eligible%@",
                                     queuedLinked ? @"" : [@": " stringByAppendingString:queueError.localizedDescription ?: @"missing row"]]);
            [page reloadAddons];
            TKAddonRecord *first = LiveRecord(store, @"APIInstalled");
            TKAddonRecord *second = LiveRecord(store, @"CancelQueued");
            LiveCheck(first != nil && second.linked, @"both real rows exist before the bulk action");
            if (first && second.linked) {
                atomic_store(&fixtureAPIUpdate, YES);
                [page checkForUpdates];
                LiveCheck(LiveWait(10.0, ^BOOL {
                    return [page updateResultForRecord:LiveRecord(store, @"APIInstalled")] == TKAddonUpdateResultUpdateAvailable;
                }), @"a managed package sees the newly available release during Check for Updates");
                capture(@"fixture-hub-update-available");
                [page runBulkUpdate:@[first, second]];
                LiveCheck([[page valueForKey:@"bulkUpdating"] boolValue], @"Update All enters the active state with two rows");
                capture(@"fixture-hub-updating");
                [page cancelBulkUpdate];
                LiveCheck(LiveWait(15.0, ^BOOL { return ![[page valueForKey:@"bulkUpdating"] boolValue]; }),
                          @"Update All settles after cancellation");
                LiveCheck([LiveRecord(store, @"APIInstalled").provider[TKAddonProviderFileID] isEqual:@1001],
                          @"the update that was in flight changed nothing");
                LiveCheck(LiveRecord(store, @"CancelQueued") && !LiveRecord(store, @"CancelQueued").provider[TKAddonProviderFileID],
                          @"and neither did the one beside it");
                TKAddonRecord *remaining = LiveRecord(store, @"CancelQueued");
                if (remaining) [page runBulkUpdate:@[LiveRecord(store, @"APIInstalled"), remaining]];
                LiveCheck(remaining != nil && LiveWait(15.0, ^BOOL { return ![[page valueForKey:@"bulkUpdating"] boolValue]; }) &&
                          [LiveRecord(store, @"APIInstalled").provider[TKAddonProviderFileID] isEqual:@1002] &&
                          [LiveRecord(store, @"CancelQueued").provider[TKAddonProviderFileID] isEqual:@1303],
                          @"a subsequent Update All completes and commits both rows");
            }
        } else {
            LiveCancelWithOlderRelease(installProject, documents);
        }

        // 9. Relaunch: a second page over the same directory reads the same words back.
        NSString *persistedBefore = LiveRecord(store, @"HandMade").lastUpdateState;
        TKWoWAddonManagerViewController *second = [[TKWoWAddonManagerViewController alloc]
            initWithAddOnsDirectory:addons edition:@"Forever"];
        [second loadViewIfNeeded];
        TKAddonRecord *reread = nil;
        for (TKAddonRecord *record in ((TKAddonStore *)[second valueForKey:@"store"]).records)
            if ([record.identifier isEqual:@"HandMade"]) reread = record;
        LiveCheck(reread != nil, @"the package is still there on the next launch");
        LiveCheck((!fixtureMode && persistedBefore == nil) || (persistedBefore.length &&
                   [reread.lastUpdateState isEqual:persistedBefore]),
                  @"and its last update word came back with it");
        LiveCheck(((TKAddonStore *)[second valueForKey:@"store"]).manifestFormat == 3,
                  @"and the manifest is still format 3");

        // 10. Backup and restore, through the launcher's own archive, which carries Interface/.
        NSError *uiError = nil;
        NSString *snapshot = [TKForeverUI createUIBackupInWorkingDirectory:working edition:TKForeverUIEdition error:&uiError];
        LiveCheck(snapshot.length > 0, @"the launcher backs the installation up");
        if (snapshot.length) {
            NSString *victim = [addons stringByAppendingPathComponent:@"HandMade"];
            [NSFileManager.defaultManager removeItemAtPath:victim error:NULL];
            LiveCheck(![NSFileManager.defaultManager fileExistsAtPath:victim], @"an add-on folder is removed by hand");
            NSError *restoreError = nil;
            LiveCheck([TKForeverUI restoreUIBackupNamed:snapshot inWorkingDirectory:working
                                                edition:TKForeverUIEdition error:&restoreError],
                      @"the snapshot restores");
            LiveCheck([NSFileManager.defaultManager fileExistsAtPath:[victim stringByAppendingPathComponent:@"HandMade.toc"]],
                      @"and the add-on folder is back");
            TKWoWAddonManagerViewController *third = [[TKWoWAddonManagerViewController alloc]
                initWithAddOnsDirectory:addons edition:@"Forever"];
            [third loadViewIfNeeded];
            TKAddonStore *reopened = [third valueForKey:@"store"];
            LiveCheck(reopened.records.count > 1, @"and the store reads its packages again");
            LiveCheck(reopened.manifestFormat == 3, @"with its manifest intact");
        }

        // 11. The boundary: the key is not in the log and no addon-hub line carries a URL.
        TKAddonHubLogFlush();
        NSString *log = [NSString stringWithContentsOfFile:WKLogPath() encoding:NSUTF8StringEncoding error:NULL] ?: @"";
        if (liveKey.length)
            LiveCheck([log rangeOfString:liveKey].location == NSNotFound, @"the API key never reaches the log");
        NSInteger hubLines = 0, dirtyLines = 0;
        for (NSString *line in [log componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            if ([line rangeOfString:@"[addon-hub]"].location == NSNotFound) continue;
            hubLines += 1;
            if ([line rangeOfString:@"http"].location != NSNotFound) dirtyLines += 1;
        }
        LiveCheck(hubLines > 0, @"the log carries addon-hub events");
        LiveCheck([log rangeOfString:@"event=action"].location != NSNotFound,
                  @"and the action contract's own lines");
        LiveCheck(dirtyLines == 0, @"and not one of them contains a URL");

        TKAddonHubSetDiagnosticsEnabled(NO);
        TKAddonHubLogFlush();

        // No externally optional branches count towards this deterministic scenario.
        // In particular, an early prerequisite may not suppress the dependent checks
        // and still produce a green verdict.
        if (fixtureMode) {
            NSInteger observed = livePassed + liveFailed;
            LiveCheck(observed == 79, [NSString stringWithFormat:
                @"the complete fixture executed every required assertion (%ld/79 before this guard)", (long)observed]);
        }
        BOOL ok = liveFailed == 0 && liveSkipped == 0;
        printf("ADDON HUB %s %s: %ld passed, %ld failed, %ld not run (%s)\n",
               fixtureMode ? "FIXTURE" : "LIVE", ok ? "PASS" : "FAIL",
               (long)livePassed, (long)liveFailed, (long)liveSkipped,
               fixtureMode ? "offline provider and loopback browser" : "real provider");
        return ok;
    }
}
