#import "LocalServiceRetry.h"
#include <math.h>

@implementation TKLocalServiceRetry {
    NSTimeInterval _timeout, _interval;
    void (^_attempt)(TKLocalServiceReply);
    void (^_waiting)(void);
    void (^_completion)(BOOL, NSString *);
    dispatch_source_t _timer;
    NSUInteger _generation;
    BOOL _started, _finished, _pending, _notified;
    // The newest unavailable attempt's own report, so a timeout says what failed.
    NSString *_lastReport;
}
- (instancetype)initWithTimeout:(NSTimeInterval)timeout interval:(NSTimeInterval)interval
                        attempt:(void (^)(TKLocalServiceReply))attempt {
    if (!(self=[super init])) return nil;
    if (!isfinite(timeout) || !isfinite(interval) || timeout<=0 || timeout>120 || interval<=0 || interval>timeout || !attempt) return nil;
    _timeout=timeout; _interval=interval; _attempt=[attempt copy];
    return self;
}
- (void)finish:(BOOL)ready report:(NSString *)report {
    if (_finished) return;
    _finished=YES; _pending=NO; _generation++;
    if (_timer) { dispatch_source_cancel(_timer); _timer=nil; }
    void (^completion)(BOOL, NSString *)=_completion;
    _completion=nil; _waiting=nil; _attempt=nil;
    if (completion) completion(ready,report);
}
- (void)startWithWaiting:(void (^)(void))waiting completion:(void (^)(BOOL, NSString *))completion {
    NSAssert(NSThread.isMainThread, @"Main thread only");
    if (_started || _finished) return;
    _started=YES; _waiting=[waiting copy]; _completion=[completion copy];
    __weak TKLocalServiceRetry *weakSelf=self;
    _timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
    dispatch_source_set_timer(_timer,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(_timeout*NSEC_PER_SEC)),DISPATCH_TIME_FOREVER,0);
    dispatch_source_set_event_handler(_timer,^{
        [weakSelf timedOut];
    });
    dispatch_resume(_timer);
    [self attempt];
}
- (void)attempt {
    if (_finished || _pending) return;
    _pending=YES;
    NSUInteger generation=++_generation;
    __weak TKLocalServiceRetry *weakSelf=self;
    _attempt(^(TKLocalServiceResult result, NSString *report) {
        dispatch_async(dispatch_get_main_queue(),^{
            TKLocalServiceRetry *self=weakSelf;
            if (!self || self->_finished || !self->_pending || self->_generation!=generation) return;
            self->_pending=NO;
            if (result!=TKLocalServiceUnavailable) { [self finish:result==TKLocalServiceReady report:report]; return; }
            if (report.length) self->_lastReport=[report copy];
            if (!self->_notified) { self->_notified=YES; if (self->_waiting) self->_waiting(); }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(self->_interval*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                TKLocalServiceRetry *self=weakSelf;
                if (self && !self->_finished && self->_generation==generation) [self attempt];
            });
        });
    });
}
- (void)timedOut {
    NSString *report=@"Local service remains unavailable. If you disabled mobile data, turn it back on. No memory preparation was started.";
    if (_lastReport.length) report=[report stringByAppendingFormat:@" Last attempt: %@",_lastReport];
    [self finish:NO report:report];
}
- (void)cancel {
    NSAssert(NSThread.isMainThread, @"Main thread only");
    [self finish:NO report:@"Local service connection cancelled. No memory preparation was started."];
}
- (void)dealloc { if (_timer) dispatch_source_cancel(_timer); }
@end

void TKResolveLocalServicePort(uint16_t defaultPort, uint16_t previousPort, BOOL (^isCurrent)(void),
                               TKLocalPortProbe probe, TKLocalPortDiscovery discover,
                               void (^completion)(uint16_t port, NSString *report)) {
    if (!isCurrent()) return;
    probe(defaultPort, ^(NSString *first, BOOL answered) {
        if (!isCurrent()) return;
        // The probe and the provider attempt are independent. If the provider
        // already found the default unavailable, a new probe response must not
        // keep this retry pinned there: the service may be moving intermittently.
        if (answered && previousPort!=defaultPort) { completion(defaultPort, first); return; }
        // Only the initial attempt waits for the Local Network prompt. Later
        // attempts refresh a failed endpoint without another long browse.
        discover(previousPort ? 2 : 30, ^(uint16_t advertised, NSString *note) {
            if (!isCurrent()) return;
            NSString *report=[NSString stringWithFormat:@"%@ %@",first,note];
            uint16_t selected=advertised ?: previousPort ?: defaultPort;
            if (selected==defaultPort) { completion(selected,report); return; }
            probe(selected, ^(NSString *second, BOOL found) {
                (void)found;
                if (!isCurrent()) return;
                // A probe is diagnostic only. The enrolled identity is still
                // verified by the provider; an endpoint cannot grant readiness.
                completion(selected,[report stringByAppendingFormat:@" %@",second]);
            });
        });
    });
}
