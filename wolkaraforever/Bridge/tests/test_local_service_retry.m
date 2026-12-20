#import "LocalServiceRetry.h"
#include <assert.h>

static void pumpUntil(BOOL (^done)(void)) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:2];
    while(!done() && limit.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    assert(done());
}
static void settle(void) {
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:0.06];
    while(limit.timeIntervalSinceNow>0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
}
// Endpoint selection is tested with injected advertisements, not with a
// real service, transport, identity, or production credentials.
static void testEndpointRefresh(void) {
    const uint16_t defaultPort=49152, firstPort=50001, movedPort=50002;
    for (unsigned moved=0;moved<2;moved++) {
        __block unsigned attempts=0, browses=0, probes=0, finished=0;
        __block uint16_t previousPort=0;
        TKLocalServiceRetry *retry=[[TKLocalServiceRetry alloc] initWithTimeout:1 interval:0.01 attempt:^(TKLocalServiceReply reply) {
            unsigned attempt=++attempts;
            assert(attempt<=2);
            TKResolveLocalServicePort(defaultPort,previousPort,^BOOL{return finished==0;},
                                      ^(uint16_t port,void (^done)(NSString *,BOOL)) {
                probes++;
                assert(port==defaultPort || port==(attempt==1?firstPort:movedPort));
                // The default service has not appeared. An initial advertised
                // port can also disappear before the provider checks it.
                done(@"probe",port==movedPort);
            },^(NSTimeInterval timeout,void (^done)(uint16_t,NSString *)) {
                browses++;
                assert(timeout==(attempt==1?30:2));
                done(attempt==1?(moved?firstPort:0):movedPort,@"synthetic browse");
            },^(uint16_t port,NSString *report) {
                assert([report containsString:@"synthetic browse"]);
                assert(port==(attempt==1?(moved?firstPort:defaultPort):movedPort));
                previousPort=port;
                // Only the synthetic provider's result decides whether to retry,
                // not the report string or the existence of an endpoint.
                reply(attempt==1?TKLocalServiceUnavailable:TKLocalServiceReady,@"provider result");
            });
        }];
        [retry startWithWaiting:nil completion:^(BOOL ready,NSString *report) {
            assert(ready && [report isEqual:@"provider result"]);
            finished++;
        }];
        pumpUntil(^BOOL{return finished!=0;});
        assert(attempts==2 && browses==2 && probes==(moved?4U:3U) && finished==1);
    }

    // A successful preliminary probe does not override a provider-certified
    // unavailable attempt. On retry, still browse for a moved advertisement,
    // even if the original endpoint answers the preliminary probe again.
    __block unsigned raceAttempts=0, raceBrowses=0, raceProbes=0, raceFinished=0;
    __block uint16_t racePrevious=0;
    TKLocalServiceRetry *race=[[TKLocalServiceRetry alloc] initWithTimeout:1 interval:0.01 attempt:^(TKLocalServiceReply reply) {
        unsigned attempt=++raceAttempts;
        assert(attempt<=2);
        TKResolveLocalServicePort(defaultPort,racePrevious,^BOOL{return raceFinished==0;},
                                  ^(uint16_t port,void (^done)(NSString *,BOOL)) {
            raceProbes++;
            assert(port==(raceProbes==3?movedPort:defaultPort));
            done(@"answer",YES);
        },^(NSTimeInterval timeout,void (^done)(uint16_t,NSString *)) {
            assert(attempt==2 && timeout==2); raceBrowses++; done(movedPort,@"new port");
        },^(uint16_t port,NSString *report) {
            assert(report.length && port==(attempt==1?defaultPort:movedPort));
            racePrevious=port;
            reply(attempt==1?TKLocalServiceUnavailable:TKLocalServiceReady,@"provider result");
        });
    }];
    [race startWithWaiting:nil completion:^(BOOL ready,NSString *report) {
        assert(ready && [report isEqual:@"provider result"]);
        raceFinished++;
    }];
    pumpUntil(^BOOL{return raceFinished!=0;});
    assert(raceAttempts==2 && raceBrowses==1 && raceProbes==3 && raceFinished==1);

    // A reachable default needs no browse; absent advertisements on retries
    // can still fall back to the previous legitimate endpoint.
    for (unsigned defaultAnswers=0;defaultAnswers<2;defaultAnswers++) {
        __block unsigned probes=0, browses=0, delivered=0;
        TKResolveLocalServicePort(defaultPort,firstPort,^BOOL{return YES;},
                                  ^(uint16_t port,void (^done)(NSString *,BOOL)) {
            probes++;
            assert(port==(probes==1?defaultPort:firstPort));
            done(@"probe",defaultAnswers!=0);
        },^(NSTimeInterval timeout,void (^done)(uint16_t,NSString *)) {
            assert(timeout==2); browses++; done(0,@"no new advertisement");
        },^(uint16_t port,NSString *report) {
            assert(report.length && port==(defaultAnswers?defaultPort:firstPort));
            delivered++;
        });
        assert(delivered==1 && probes==(defaultAnswers?1U:2U) && browses==(defaultAnswers?0U:1U));
    }

    // A late discovery callback must not probe a new port or hand it to the
    // provider after the original setup has stopped.
    __block BOOL current=YES;
    __block void (^lateDiscovery)(uint16_t,NSString *);
    __block unsigned probes=0, delivered=0;
    TKResolveLocalServicePort(defaultPort,firstPort,^BOOL{return current;},
                              ^(uint16_t port,void (^done)(NSString *,BOOL)) {
        assert(port==defaultPort); probes++; done(@"unavailable",NO);
    },^(NSTimeInterval timeout,void (^done)(uint16_t,NSString *)) {
        assert(timeout==2); lateDiscovery=[done copy];
    },^(uint16_t port,NSString *report) {
        (void)port; (void)report; delivered++;
    });
    current=NO;
    lateDiscovery(movedPort,@"late");
    assert(probes==1 && delivered==0);
    puts("LOCAL-SERVICE ENDPOINT PASS: appearance, movement, default probe/provider disagreement, default fast path, cached fallback and stale discovery (6 cases)");
}

int main(void) { @autoreleasepool {
    // Unavailable twice, then ready. Duplicated/stale replies cannot start a
    // second attempt or finish the new one, even when delivered off-main.
    __block NSUInteger attempts=0, waiting=0, completed=0;
    __block TKLocalServiceReply stale;
    TKLocalServiceRetry *retry=[[TKLocalServiceRetry alloc] initWithTimeout:1 interval:0.01 attempt:^(TKLocalServiceReply reply) {
        attempts++;
        if(attempts==1) { stale=[reply copy]; reply(TKLocalServiceUnavailable,@"offline"); reply(TKLocalServiceReady,@"duplicate"); }
        else if(attempts==2) { stale(TKLocalServiceReady,@"late"); reply(TKLocalServiceUnavailable,@"still offline"); }
        else dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{ reply(TKLocalServiceReady,@"ready"); });
    }];
    [retry startWithWaiting:^{waiting++;} completion:^(BOOL ready,NSString *report) {
        assert(ready && [report isEqual:@"ready"] && NSThread.isMainThread); completed++;
    }];
    pumpUntil(^BOOL{return completed>0;});
    [retry cancel]; stale(TKLocalServiceUnavailable,@"late"); settle();
    assert(attempts==3 && waiting==1 && completed==1);

    // Authentication/protocol failure is terminal, not a network retry.
    attempts=waiting=completed=0;
    retry=[[TKLocalServiceRetry alloc] initWithTimeout:1 interval:0.01 attempt:^(TKLocalServiceReply reply) {
        attempts++; reply(TKLocalServiceFailed,@"proof rejected");
    }];
    [retry startWithWaiting:^{waiting++;} completion:^(BOOL ready,NSString *report) {
        assert(!ready && [report isEqual:@"proof rejected"]); completed++;
    }];
    pumpUntil(^BOOL{return completed>0;}); settle();
    assert(attempts==1 && waiting==0 && completed==1);

    // Missing callbacks expire; no concurrent request is started. Late success
    // after timeout or cancellation never grants readiness.
    for(unsigned cancel=0;cancel<2;cancel++) {
        attempts=completed=0;
        retry=[[TKLocalServiceRetry alloc] initWithTimeout:0.04 interval:0.01 attempt:^(TKLocalServiceReply reply) {
            attempts++; stale=[reply copy];
        }];
        [retry startWithWaiting:nil completion:^(BOOL ready,NSString *report) {
            assert(!ready && report.length); completed++;
        }];
        if(cancel) [retry cancel];
        pumpUntil(^BOOL{return completed>0;}); stale(TKLocalServiceReady,@"late"); settle();
        assert(attempts==1 && completed==1);
    }
    // Cancelling while a retry is scheduled also prevents that attempt. The interval is long
    // enough that the cancel always lands first: at 0.03 s a loaded machine (a hosted runner
    // under the sanitizers, 2026-11-21) ran the scheduled retry before the cancel, and the
    // check read two attempts where the code had done nothing wrong.
    attempts=completed=waiting=0;
    retry=[[TKLocalServiceRetry alloc] initWithTimeout:1 interval:0.5 attempt:^(TKLocalServiceReply reply) {
        attempts++; reply(TKLocalServiceUnavailable,@"offline");
    }];
    [retry startWithWaiting:^{waiting++;} completion:^(BOOL ready,NSString *report) {
        (void)report; assert(!ready); completed++;
    }];
    pumpUntil(^BOOL{return waiting>0;}); [retry cancel]; settle();
    assert(attempts==1 && completed==1);
    assert(![[TKLocalServiceRetry alloc] initWithTimeout:0 interval:1 attempt:^(TKLocalServiceReply r){(void)r;}]);
    testEndpointRefresh();
    puts("PASS: local service recovery, sequential retries, terminal proof failure, deadlines, cancellation and stale callbacks");
} }
