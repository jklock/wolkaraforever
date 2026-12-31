#import "AddonInstallQueue.h"

const double TKAddonJobDownloadShare=0.85;
NSNotificationName const TKAddonInstallQueueDidChangeNotification=@"TKAddonInstallQueueDidChange";
static const NSUInteger TKAddonDownloadsAtOnce=2;

@interface TKAddonInstallJob ()
@property(nonatomic) TKAddonJobState state;
@property(nonatomic) int64_t received, size;
@property(nonatomic) double reached;
@property(nonatomic, copy, nullable) NSDictionary *details;
@property(nonatomic, nullable) NSError *error;
@property(nonatomic) NSUInteger attempt;                    // answers for an earlier attempt are dropped
@property(nonatomic, nullable) NSURLSessionDownloadTask *task;
@property(nonatomic, nullable) NSURL *archive;              // downloaded, waiting for its install
@property(nonatomic, nullable) NSProgress *progress;        // the install
@property(nonatomic, copy) void (^prepare)(TKAddonJobRequest);
@property(nonatomic, copy) BOOL (^install)(NSURL *, NSError **);
@property(nonatomic, copy, nullable) void (^completion)(BOOL, NSError *_Nullable);
@end
@implementation TKAddonInstallJob
- (instancetype)initWithKey:(NSString *)key name:(NSString *)name { if((self=[super init])) { _key=[key copy];_name=[name copy]; } return self; }
- (double)fraction {
    double now=0;
    if (_state==TKAddonJobDownloading) now=_size>0?TKAddonJobDownloadShare*MIN(1.0,(double)_received/_size):0;
    else if (_state==TKAddonJobInstalling) now=TKAddonJobDownloadShare+(1-TKAddonJobDownloadShare)*(_progress?_progress.fractionCompleted:0);
    return _reached=MAX(_reached,now);
}
// The extractor's work is the whole of the install's progress, so once it is complete only the
// store's own transaction is left.
- (BOOL)canStop { return !_progress || _progress.fractionCompleted<1; }
@end

@interface TKAddonInstallQueue () <NSURLSessionDownloadDelegate>
@end
@implementation TKAddonInstallQueue {
    NSMutableArray<TKAddonInstallJob *> *_jobs;
    NSURLSession *_session;
    dispatch_queue_t _installing;
    BOOL _installRunning;
    NSTimer *_ticker;
}
+ (TKAddonInstallQueue *)shared {
    static TKAddonInstallQueue *shared; static dispatch_once_t once;
    dispatch_once(&once, ^{ shared=[[self alloc] initWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration]; });
    return shared;
}
- (instancetype)initWithConfiguration:(NSURLSessionConfiguration *)configuration {
    if ((self=[super init])) {
        _jobs=[NSMutableArray new];
        _session=[NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:NSOperationQueue.mainQueue];
        _installing=dispatch_queue_create("wolkaraforever.addons.install", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    }
    return self;
}
- (NSArray<TKAddonInstallJob *> *)jobs { return [_jobs copy]; }
- (nullable TKAddonInstallJob *)jobForKey:(NSString *)key {
    for (TKAddonInstallJob *job in _jobs) if ([job.key isEqual:key]) return job;
    return nil;
}
- (NSUInteger)activeCount {
    NSUInteger count=0; for (TKAddonInstallJob *job in _jobs) count+=job.state!=TKAddonJobFailed;
    return count;
}
- (double)fraction {
    double sum=0; NSUInteger count=self.activeCount;
    for (TKAddonInstallJob *job in _jobs) if (job.state!=TKAddonJobFailed) sum+=job.fraction;
    return count?sum/count:0;
}
- (nullable TKAddonInstallJob *)addKey:(NSString *)key name:(NSString *)name size:(int64_t)size details:(nullable NSDictionary *)details
    prepare:(void (^)(TKAddonJobRequest))prepare install:(BOOL (^)(NSURL *, NSError **))install
    completion:(nullable void (^)(BOOL, NSError *_Nullable))completion {
    TKAddonInstallJob *old=[self jobForKey:key];
    if (old && old.state!=TKAddonJobFailed) return nil;
    if (old) [_jobs removeObjectIdenticalTo:old];
    TKAddonInstallJob *job=[[TKAddonInstallJob alloc] initWithKey:key name:name];
    job.size=MAX(size,0); job.details=details; job.prepare=prepare; job.install=install; job.completion=completion;
    [_jobs addObject:job];
    [self advance];
    return job;
}

#pragma mark - Moving on

// Starts whatever may start now. Every change of state ends here.
- (void)advance {
    NSUInteger downloading=0;
    for (TKAddonInstallJob *job in _jobs) downloading+=job.state==TKAddonJobDownloading;
    for (TKAddonInstallJob *job in [_jobs copy]) {
        if (job.state!=TKAddonJobWaiting) continue;
        if (job.archive) { if (!_installRunning) [self startInstall:job]; }
        else if (downloading<TKAddonDownloadsAtOnce) { downloading++; [self startDownload:job]; }
    }
    BOOL moving=self.activeCount>0;
    if (moving && !_ticker) {
        __weak TKAddonInstallQueue *weakSelf=self;
        _ticker=[NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) { if (weakSelf) [weakSelf announce]; else [timer invalidate]; }];
        [NSRunLoop.mainRunLoop addTimer:_ticker forMode:NSRunLoopCommonModes];
    } else if (!moving) { [_ticker invalidate]; _ticker=nil; }
    [self announce];
}
- (void)announce { [NSNotificationCenter.defaultCenter postNotificationName:TKAddonInstallQueueDidChangeNotification object:self]; }
- (void)startDownload:(TKAddonInstallJob *)job {
    job.state=TKAddonJobDownloading; job.received=0;
    NSUInteger attempt=++job.attempt;
    __weak TKAddonInstallQueue *weakSelf=self;
    job.prepare(^(NSURLRequest *request, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            TKAddonInstallQueue *self=weakSelf;
            if (!self || job.attempt!=attempt || job.state!=TKAddonJobDownloading) return;
            if (!request) { [self finish:job error:error]; return; }
            job.task=[self->_session downloadTaskWithRequest:request];
            [job.task resume];
        });
    });
}
- (void)startInstall:(TKAddonInstallJob *)job {
    _installRunning=YES; job.state=TKAddonJobInstalling;
    NSProgress *progress=job.progress=[NSProgress discreteProgressWithTotalUnitCount:1];
    NSURL *archive=job.archive;
    dispatch_async(_installing, ^{
        NSError *error=nil;
        [progress becomeCurrentWithPendingUnitCount:1];
        BOOL ok=job.install(archive,&error);
        [progress resignCurrent];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_installRunning=NO;
            // A stop that came too late changed nothing: the add-on is installed.
            NSError *cause=ok?nil:progress.cancelled?[self stopped]:error?:[NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil];
            [self finish:job error:cause];
        });
    });
}
- (NSError *)stopped { return [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]; }
// Only a failure stays on the list, so that its row can offer Retry.
- (void)finish:(TKAddonInstallJob *)job error:(nullable NSError *)error {
    if (job.archive) [NSFileManager.defaultManager removeItemAtURL:job.archive error:NULL];
    job.archive=nil; job.task=nil; job.progress=nil; job.reached=0; job.error=error; job.attempt++;
    BOOL stopped=[error.domain isEqual:NSCocoaErrorDomain] && error.code==NSUserCancelledError;
    if (error && !stopped) job.state=TKAddonJobFailed; else [_jobs removeObjectIdenticalTo:job];
    if (job.completion) job.completion(!error,error);
    [self advance];
}

#pragma mark - The player's own choices

- (void)stopKey:(NSString *)key {
    TKAddonInstallJob *job=[self jobForKey:key];
    if (!job) return;
    if (job.state==TKAddonJobFailed) { [_jobs removeObjectIdenticalTo:job]; [self advance]; return; }
    if (job.state==TKAddonJobInstalling) { if (job.canStop) [job.progress cancel]; return; }
    NSURLSessionDownloadTask *task=job.task;
    [self finish:job error:[self stopped]];
    [task cancel];
}
- (void)stopAll {
    // Those still waiting go first, or stopping one download would start the next.
    for (NSNumber *state in @[@(TKAddonJobFailed),@(TKAddonJobWaiting),@(TKAddonJobDownloading),@(TKAddonJobInstalling)])
        for (TKAddonInstallJob *job in [_jobs copy]) if (job.state==state.integerValue) [self stopKey:job.key];
}
- (void)retryKey:(NSString *)key {
    TKAddonInstallJob *job=[self jobForKey:key];
    if (job.state!=TKAddonJobFailed) return;
    job.error=nil; job.state=TKAddonJobWaiting;
    [self advance];
}

#pragma mark - The download

- (nullable TKAddonInstallJob *)jobForTask:(NSURLSessionTask *)task {
    for (TKAddonInstallJob *job in _jobs) if (job.task==task) return job;
    return nil;
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)written
    totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected {
    TKAddonInstallJob *job=[self jobForTask:task];
    job.received=total; if (expected>0) job.size=expected;
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)location {
    TKAddonInstallJob *job=[self jobForTask:task];
    if (!job) return;
    NSHTTPURLResponse *response=[task.response isKindOfClass:NSHTTPURLResponse.class]?(NSHTTPURLResponse *)task.response:nil;
    if (response && (response.statusCode<200 || response.statusCode>=300)) return;   // told below
    // The file is gone when this method returns.
    NSURL *kept=[[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".zip"]];
    NSError *error=nil;
    if (![NSFileManager.defaultManager moveItemAtURL:location toURL:kept error:&error]) { [self finish:job error:error]; return; }
    job.task=nil; job.archive=kept; job.reached=TKAddonJobDownloadShare; job.state=TKAddonJobWaiting;
    [self advance];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(nullable NSError *)error {
    TKAddonInstallJob *job=[self jobForTask:task];
    if (job) [self finish:job error:error?:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
}
@end
