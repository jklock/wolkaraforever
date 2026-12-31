// The add-on install queue, against a download service this test answers by hand.
#import "AddonInstallQueue.h"
#include <stdatomic.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL %d: %s\n", __LINE__, #x); exit(1); } checks++; } while (0)
static int checks;
static NSMutableDictionary<NSString *, NSURLProtocol *> *service;    // by host, for each open download
@interface Service : NSURLProtocol @end
@implementation Service
+ (BOOL)canInitWithRequest:(NSURLRequest *)r { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }
- (void)startLoading { @synchronized(service) { service[self.request.URL.host]=self; } }
- (void)stopLoading { @synchronized(service) { [service removeObjectForKey:self.request.URL.host]; } }
@end
static BOOL until(BOOL (^done)(void)) {
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:5];
    while (!done()) { if (end.timeIntervalSinceNow<0) return NO; [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; }
    return YES;
}
static NSURLProtocol *open_(NSString *host) { @synchronized(service) { return service[host]; } }
static void answer(NSString *host, NSInteger status, NSUInteger bytes, BOOL finish) {
    CHECK(until(^{ return (BOOL)(open_(host)!=nil); }));
    NSURLProtocol *p=open_(host);
    [p.client URLProtocol:p didReceiveResponse:[[NSHTTPURLResponse alloc] initWithURL:p.request.URL statusCode:status HTTPVersion:nil headerFields:@{@"Content-Length":@"4000000"}] cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [p.client URLProtocol:p didLoadData:[NSMutableData dataWithLength:bytes]];
    if (finish) [p.client URLProtocolDidFinishLoading:p];
}
int main(void) { @autoreleasepool {
    service=[NSMutableDictionary new];
    NSURLSessionConfiguration *configuration=NSURLSessionConfiguration.ephemeralSessionConfiguration; configuration.protocolClasses=@[Service.class];
    TKAddonInstallQueue *queue=[[TKAddonInstallQueue alloc] initWithConfiguration:configuration];
    NSMutableDictionary<NSString *, id> *ended=[NSMutableDictionary new]; NSMutableArray<NSURL *> *archives=[NSMutableArray new];
    dispatch_semaphore_t gate=dispatch_semaphore_create(0);
    __block atomic_int installing=0, most=0; __block BOOL refuse=NO;
    TKAddonInstallJob *(^add)(NSString *)=^(NSString *key) {
        return [queue addKey:key name:key size:4000000 details:nil prepare:^(TKAddonJobRequest found) {
            found([NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://%@/a.zip",key]]],nil);
        } install:^BOOL(NSURL *archive, NSError **error) {
            int now=atomic_fetch_add(&installing,1)+1; if (now>atomic_load(&most)) atomic_store(&most,now);
            @synchronized(archives) { [archives addObject:archive]; }
            NSProgress *work=[NSProgress progressWithTotalUnitCount:2]; work.completedUnitCount=1;
            dispatch_semaphore_wait(gate,DISPATCH_TIME_FOREVER);
            BOOL ok=!work.cancelled && !refuse; if (ok) work.completedUnitCount=2;
            else if (error) *error=[NSError errorWithDomain:@"test" code:7 userInfo:nil];
            atomic_fetch_sub(&installing,1); return ok;
        } completion:^(BOOL ok, NSError *error) { ended[key]=ok?@YES:error; }];
    };
    TKAddonInstallJob *a=add(@"a"), *b=add(@"b"), *c=add(@"c"), *d=add(@"d");
    CHECK(a.state==TKAddonJobDownloading && b.state==TKAddonJobDownloading && c.state==TKAddonJobWaiting && d.state==TKAddonJobWaiting);
    CHECK(!add(@"a") && queue.activeCount==4);
    // Progress, and the size the service gives.
    answer(@"a",200,2000000,NO); CHECK(until(^{ return (BOOL)(a.received==2000000); }));
    CHECK(fabs(a.fraction-TKAddonJobDownloadShare/2)<1e-9 && fabs(queue.fraction-a.fraction/4)<1e-9);
    // A finished download frees its place; both archives then install one after the other.
    answer(@"b",200,4000000,YES); CHECK(until(^{ return (BOOL)(b.state==TKAddonJobInstalling); })); CHECK(c.state==TKAddonJobDownloading && d.state==TKAddonJobWaiting);
    CHECK(until(^{ return (BOOL)(b.fraction>TKAddonJobDownloadShare+0.05); })); CHECK(b.canStop);
    NSURLProtocol *pa=open_(@"a"); [pa.client URLProtocol:pa didLoadData:[NSMutableData dataWithLength:2000000]]; [pa.client URLProtocolDidFinishLoading:pa];
    CHECK(until(^{ return (BOOL)(a.state==TKAddonJobWaiting); }));
    CHECK(a.state==TKAddonJobWaiting && a.fraction>=TKAddonJobDownloadShare && d.state==TKAddonJobDownloading);
    dispatch_semaphore_signal(gate); CHECK(until(^{ return (BOOL)(ended[@"b"]!=nil && a.state==TKAddonJobInstalling); }));
    CHECK([ended[@"b"] isEqual:@YES] && ![queue jobForKey:@"b"]);
    // Stopped while installing.
    CHECK(until(^{ return (BOOL)(atomic_load(&installing)==1); }));
    [queue stopKey:@"a"]; dispatch_semaphore_signal(gate); CHECK(until(^{ return (BOOL)(ended[@"a"]!=nil); }));
    CHECK([ended[@"a"] code]==NSUserCancelledError && ![queue jobForKey:@"a"]);
    // A refusal by the service stays on the list, and Retry starts it again.
    answer(@"c",403,10,YES); CHECK(until(^{ return (BOOL)(c.state==TKAddonJobFailed); })); CHECK(ended[@"c"] && c.error && queue.activeCount==1);
    [ended removeObjectForKey:@"c"]; [queue retryKey:@"c"]; CHECK(c.state==TKAddonJobDownloading && !c.error && c.fraction==0);
    answer(@"c",200,4000000,YES); CHECK(until(^{ return (BOOL)(c.state==TKAddonJobInstalling); }));
    // The install fails.
    refuse=YES; dispatch_semaphore_signal(gate); CHECK(until(^{ return (BOOL)(c.state==TKAddonJobFailed); })); CHECK(c.error.code==7); refuse=NO;
    [queue stopKey:@"c"]; CHECK(![queue jobForKey:@"c"]);
    // Stop All: nothing that was waiting starts.
    add(@"e"); add(@"f"); [queue stopAll]; CHECK(!queue.jobs.count && [ended[@"d"] code]==NSUserCancelledError && [ended[@"f"] code]==NSUserCancelledError);
    CHECK(until(^{ return (BOOL)(open_(@"d")==nil); })); CHECK(!open_(@"f") && queue.fraction==0);
    CHECK(atomic_load(&most)==1);
    for (NSURL *archive in archives) CHECK(![NSFileManager.defaultManager fileExistsAtPath:archive.path]);
    printf("ADDON INSTALL QUEUE PASS: %d checks\n",checks);
} return 0; }
