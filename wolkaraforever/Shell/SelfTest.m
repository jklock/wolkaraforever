// WolkaraForever: the self-tests the app runs on itself, on the device. See SelfTest.h for why.
//
// Two habits are kept everywhere below, because a self-test that lies is worse than none:
// every check says what it is checking, and the app reports which case it actually hit rather
// than the case that would be most flattering. The speech checks, for instance, say whether a
// microphone was opened at all.

#import "SelfTest.h"
#import "WolkaraForeverLog.h"
#import "../WoW/ForeverUI.h"
#import "../App/WolkaraForeverTheme.h"
#import "../App/WKLocalization.h"
#import "../WoW/WoWViewController.h"
#import "../WoW/AddonCredentialStore.h"
#import "../WoW/AddonManager.h"
#import "../WoW/AddonStore.h"
#import "../WoW/AddonHubLog.h"
#import "../WoW/AddonDiagnosticsViewController.h"
#import "../WoW/CurseForgeClient.h"
#import <CommonCrypto/CommonDigest.h>
#import "../Input/InputElement.h"
#import "../Input/InputRouter.h"
#import "../Controller/ControllerInspector.h"
#import "../Input/Trigger.h"
#import "../Voice/Dictation.h"
#import "../Voice/AudioSessionCoordinator.h"
#import "../Voice/VoiceSettings.h"
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import "LaunchProgressView.h"
#import "ProcessEnd.h"
#import "AppLibrary.h"
#include <math.h>
#include <unistd.h>

NSString *const AKSelfTestInput = @"input";
NSString *const AKSelfTestVoice = @"voice";
NSString *const AKSelfTestMic = @"mic";
NSString *const AKSelfTestDictationTarget = @"dictation-target";
NSString *const AKSelfTestForeverUI = @"forever-ui";
NSString *const AKSelfTestForeverUIClean = @"forever-ui-clean";
NSString *const AKSelfTestRenderProfile = @"render-profile";
NSString *const AKSelfTestCurseForge = @"curseforge";
NSString *const AKSelfTestSpeechFile = @"speech-file";
NSString *const AKSelfTestAddonsPage = @"addons-page";
NSString *const AKSelfTestProvider = @"addons-provider";
/// Every control on the home page, pressed on the installed build, with a screenshot either side
/// of each press in Documents/qa/. It puts back everything it touches and names, in its own log,
/// the controls it does not press and which check owns each of them.
NSString *const AKSelfTestControls = @"controls";
NSString *const AKSelfTestLanguage = @"language";
NSString *const AKSelfTestLatency = @"latency";
NSString *const AKSelfTestHostPresentation = @"host-presentation";

#pragma mark - Recording what happened

// One check at a time, logged as it runs, so the app's own log reads like a fixture's output
// and the first thing that was wrong is the thing the verdict names.
@interface AKSelfTestRecorder : NSObject
@property (nonatomic) NSUInteger passed;
@property (nonatomic) NSUInteger total;
@property (nonatomic, copy, nullable) NSString *firstFailure;
@property (nonatomic, copy) NSString *detail;
- (void)check:(BOOL)condition _:(NSString *)what;
@end

@implementation AKSelfTestRecorder
- (void)check:(BOOL)condition _:(NSString *)what {
    self.total++;
    if (condition) {
        self.passed++;
        WKLog("selftest", @"ok   %@", what);
        return;
    }
    if (!self.firstFailure) self.firstFailure = what;
    WKLog("selftest", @"FAIL %@", what);
}
@end

// Sleeps without blocking the main queue, because the main queue is where the app's own callbacks
// arrive. The first version of this pumped the run loop with `runMode:beforeDate:` instead, from
// inside a main-queue block, and that cannot work: libdispatch will not drain the main queue while
// a block from it is already running, so the speech framework's authorization callback - which the
// app deliberately dispatches to the main queue - was never delivered, and the test sat in
// Authorizing for ten seconds with the answer already waiting.
static void AKSelfTestSleep(NSTimeInterval seconds) {
    [NSThread sleepForTimeInterval:seconds];
}

// Runs a block on the main queue and waits for it, from wherever this is called. The input checks
// and the dictation calls have to be on the main queue - the router asserts it - and the voice
// checks must not be, so both exist here.
static void AKSelfTestOnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) { block(); return; }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{ block(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

static BOOL AKSelfTestIsRecordingCategory(NSString *category) {
    return [category isEqualToString:AVAudioSessionCategoryRecord] ||
           [category isEqualToString:AVAudioSessionCategoryPlayAndRecord];
}

#pragma mark - Putting the user's settings back

// The self-test uses the real defaults store, because that is where the bug would be. It takes
// a copy of every key it can touch first, and puts the copy back at the end - including
// removing keys that were not there. A self-test that ate the user's mapping would be a worse
// fault than anything it looks for.
@interface AKSelfTestSettings : NSObject
- (instancetype)init;
- (void)restore;
// Every key this class saves and puts back: each stored mapping, plus the voice settings.
+ (NSArray<NSString *> *)keysToRestore;
// The keys to put back: those that were there when the snapshot was taken, plus any this test
// created afterwards. Restoring only the first set is how the first version of this left its own
// mapping behind - and the last check of the input test is what caught it, on the device.
+ (NSArray<NSString *> *)restoreKeysForSnapshot:(NSDictionary *)snapshot;
@property (nonatomic, readonly) NSDictionary *snapshot;
@end

@implementation AKSelfTestSettings {
    NSArray<NSString *> *_keys;
    NSDictionary *_snapshot;
    BOOL _enabled;
    AKVoiceMode _mode;
}
+ (NSArray<NSString *> *)keysToRestore {
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithObjects:
        @"AKVoiceEnabled", @"AKVoiceMode", @"AKVoiceAutoSubmit", @"AKVoiceTrailingSpace",
        @"AKVoiceCustomWords", nil];
    for (NSString *key in NSUserDefaults.standardUserDefaults.dictionaryRepresentation.allKeys) {
        if ([key hasPrefix:@"AKInputTrigger."]) [keys addObject:key];
    }
    return keys;
}

+ (NSArray<NSString *> *)restoreKeysForSnapshot:(NSDictionary *)snapshot {
    NSMutableArray<NSString *> *keys = [[self keysToRestore] mutableCopy];
    for (NSString *key in snapshot.allKeys) if (![keys containsObject:key]) [keys addObject:key];
    return keys;
}

- (instancetype)init {
    if ((self = [super init])) {
        _keys = [AKSelfTestSettings keysToRestore];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSMutableDictionary *saved = [NSMutableDictionary dictionary];
        for (NSString *key in _keys) {
            id value = [defaults objectForKey:key];
            if (value) saved[key] = value;
        }
        _snapshot = saved;
        // The three settings the app caches are put back through their setters, so the
        // in-memory copy and the store agree and the adapter is told the answer again.
        _enabled = AKVoiceSettings.shared.enabled;
        _mode = AKVoiceSettings.shared.mode;
    }
    return self;
}
- (NSDictionary *)snapshot { return _snapshot; }

- (void)restore {
    AKVoiceSettings *settings = AKVoiceSettings.shared;
    // The cached settings first: going through their setters is what tells the adapter and the
    // router that something changed.
    settings.enabled = _enabled;
    settings.mode = _mode;
    // The exact bytes last, because setting the mode rewrites every stored mapping - including
    // dropping fields that no longer mean anything - and the promise here is that the user's
    // store is left exactly as it was found. Writing the snapshot afterwards wins.
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    for (NSString *key in [AKSelfTestSettings restoreKeysForSnapshot:_snapshot]) {
        if (_snapshot[key]) [defaults setObject:_snapshot[key] forKey:key];
        else [defaults removeObjectForKey:key];
    }
    [AKInputRouter.shared applyMappings];
}
@end

#pragma mark - Input

// The device id the input checks use. Not a real one, so that nothing the user has mapped can
// be adopted by accident, and so that everything these checks write is removed again - which
// the last two checks are about.
static NSString *const AKSelfTestDevice = @"selftest.pad";

static void AKSelfTestRunInput(AKSelfTestRecorder *recorder) {
    // --- The matching rule, which the router fires on and ownership is decided by ---
    [recorder check:([AKTrigger element:@"controller.button.a" covers:@"controller.button.a"]) _:@"an exact element id is covered"];
    [recorder check:(![AKTrigger element:@"controller.button.a" covers:@"controller.button.b"]) _:@"and a different one is not"];
    [recorder check:([AKTrigger element:@"controller.button." covers:@"controller.button.b"]) _:@"a family covers every element in it"];
    [recorder check:(![AKTrigger element:@"controller.button." covers:@"keyboard.key.4"]) _:@"and not another kind"];
    [recorder check:([AKTrigger element:AKTriggerAnyElement covers:@"keyboard.key.4"]) _:@"any covers everything, as the learning screen means it"];

    // --- What may be stored. A mapping is the user's choice; these are the values that are
    // not a choice, and each one would be a mapping nobody made. ---
    [recorder check:([AKTrigger validatedStoredForm:@{ @"element": @"keyboard.key.70", @"pattern": @0 }] != nil) _:@"a plain mapping is stored"];
    [recorder check:([AKTrigger validatedStoredForm:@{ @"element": @"system.screenshot", @"pattern": @0 }] == nil) _:@"a system signal is never stored"];
    [recorder check:([AKTrigger validatedStoredForm:@{ @"element": AKTriggerAnyElement, @"pattern": @0 }] == nil) _:@"and neither is any"];
    [recorder check:([AKTrigger validatedStoredForm:@{ @"element": @"keyboard.key.70", @"pattern": @1 }] == nil) _:@"a retired pattern is refused"];
    [recorder check:([AKTrigger validatedStoredForm:@{ @"element": @"keyboard.key.70", @"pattern": @0.5 }] == nil) _:@"and so is a fractional one"];
    [recorder check:([AKTrigger validatedStoredForm:@{ @"element": [@"keyboard.key." stringByAppendingString:[@"" stringByPaddingToLength:200 withString:@"7" startingAtIndex:0]], @"pattern": @0 }] == nil) _:@"and an over-long element"];

    // --- Element ids are stable across the values the inspector reports, which is what makes a
    // stored mapping still mean the same button the next time. ---
    NSString *key70 = AKInputElementForKeyboardKey(70);
    [recorder check:([key70 isEqualToString:AKInputElementCanonicalized(key70)]) _:@"a key id is already canonical"];
    [recorder check:([AKInputElementCanonicalized(@"Button Share") isEqualToString:@"controller.button.share"]) _:@"a legacy name is migrated to its id"];

    // --- The router's own learning path, on a device id of its own ---
    // This id belongs to the test and to nothing else, and an earlier build of the test left
    // its key behind. Cleared first: the snapshot below would faithfully put such a leftover
    // back, and a self-test should not inherit its own litter. What the last checks are about is
    // what *this* run writes and puts back.
    [AKTrigger forgetTriggerForDevice:AKSelfTestDevice defaults:NSUserDefaults.standardUserDefaults];
    AKSelfTestSettings *settings = [[AKSelfTestSettings alloc] init];
    AKInputRouter *router = AKInputRouter.shared;
    // The shell installs these to drive dictation (main.m). They are put back at the end,
    // because a self-test that left the app unable to start dictation would be a fault rather
    // than a test. They are replaced rather than chained on purpose: chaining would have this
    // test start a real dictation session every time it feeds a press.
    void (^previousLearned)(AKTrigger *, NSString *) = router.onLearned;
    void (^previousFired)(AKTrigger *, AKInputEvent *) = router.onTrigger;
    void (^previousBegan)(AKTrigger *, AKInputEvent *) = router.onTriggerBegan;
    void (^previousEnded)(AKTrigger *, AKInputEvent *) = router.onTriggerEnded;
    [router cancelLearning];
    NSMutableArray<AKTrigger *> *adopted = [NSMutableArray array];
    router.onLearned = ^(AKTrigger *trigger, NSString *device) { [adopted addObject:trigger]; };
    [router beginLearning];
    [recorder check:router.learning _:@"the mapper arms"];
    // Reported the way the inspector reports a controller: an element, a value, a press, and
    // the device it came from. This is our own code feeding our own router - nothing is pressed
    // in any application, and no game is running while a self-test runs.
    [router reportElement:@"controller.button.a" value:1 pressed:YES device:AKSelfTestDevice source:AKInputSourceController];
    [recorder check:(adopted.count == 1) _:@"the first press that arrives is adopted"];
    [recorder check:(!router.learning) _:@"and arming ends with it"];
    [recorder check:(adopted.firstObject != nil && [adopted.firstObject.element isEqualToString:@"controller.button.a"]) _:@"as the canonical element id"];
    [router reportElement:@"controller.button.a" value:0 pressed:NO device:AKSelfTestDevice source:AKInputSourceController];

    // The router writes nothing itself - there is one owner of what is remembered - so the
    // store call below is the one the voice page makes when that callback fires. What this
    // proves is the router firing from a mapping the settings stored; that the *page* wires the
    // two together is what the simulator fixture proves.
    AKVoiceSettings *voice = AKVoiceSettings.shared;
    [voice setLearnedElement:@"controller.button.a" forDevice:AKSelfTestDevice];
    voice.enabled = YES;
    __block NSUInteger began = 0, ended = 0, fired = 0;
    router.onTriggerBegan = ^(AKTrigger *trigger, AKInputEvent *event) { began++; };
    router.onTriggerEnded = ^(AKTrigger *trigger, AKInputEvent *event) { ended++; };
    router.onTrigger = ^(AKTrigger *trigger, AKInputEvent *event) { fired++; };
    [recorder check:(voice.mode == AKVoiceModeHold) _:@"hold to talk is the mode until the user chooses otherwise"];
    [router reportElement:@"controller.button.a" value:1 pressed:YES device:AKSelfTestDevice source:AKInputSourceController];
    [router reportElement:@"controller.button.a" value:1 pressed:YES device:AKSelfTestDevice source:AKInputSourceController];
    [router reportElement:@"controller.button.a" value:0 pressed:NO device:AKSelfTestDevice source:AKInputSourceController];
    [router reportElement:@"controller.button.a" value:0 pressed:NO device:AKSelfTestDevice source:AKInputSourceController];
    [recorder check:(began == 1 && ended == 1) _:@"a held button starts dictation once and ends it once, repeat samples and all"];

    // The same mapping in the other mode fires on the press alone, which is what the mode means.
    voice.mode = AKVoiceModeToggle;
    [router reportElement:@"controller.button.a" value:1 pressed:YES device:AKSelfTestDevice source:AKInputSourceController];
    [router reportElement:@"controller.button.a" value:0 pressed:NO device:AKSelfTestDevice source:AKInputSourceController];
    [recorder check:(fired == 1) _:@"and in the other mode it fires once, on the press"];

    // --- The user's own settings, exactly as they were ---
    [settings restore];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *different = nil;
    for (NSString *key in [AKSelfTestSettings restoreKeysForSnapshot:settings.snapshot]) {
        id before = settings.snapshot[key];
        id after = [defaults objectForKey:key];
        if (before != after && ![before isEqual:after]) { different = key; break; }
    }
    [recorder check:(different == nil) _:[NSString stringWithFormat:@"every setting this test touched is exactly as it was%@",
        different ? [NSString stringWithFormat:@" (%@ differs)", different] : @""]];
    NSString *mappedKey = [AKTrigger defaultsKeyForDevice:AKSelfTestDevice];
    id leftBehind = [defaults objectForKey:mappedKey];
    NSMutableArray<NSString *> *remaining = [NSMutableArray array];
    for (NSString *key in defaults.dictionaryRepresentation.allKeys) {
        if ([key hasPrefix:@"AKInputTrigger."]) [remaining addObject:key];
    }
    [recorder check:(leftBehind == nil) _:[NSString stringWithFormat:@"including the mapping this test made, which is gone (key %@ = %@; stored mappings left: %@)",
        mappedKey, leftBehind ?: @"nothing", remaining.count ? [remaining componentsJoinedByString:@", "] : @"none"]];
    // And the router no longer fires from it: the mapping is not merely absent from the store.
    NSUInteger quiet = fired;
    [router reportElement:@"controller.button.a" value:1 pressed:YES device:AKSelfTestDevice source:AKInputSourceController];
    [router reportElement:@"controller.button.a" value:0 pressed:NO device:AKSelfTestDevice source:AKInputSourceController];
    [recorder check:(fired == quiet) _:@"so pressing that button now does nothing at all"];
    // And the app is put back as it was found here too: the handlers the shell installed.
    router.onLearned = previousLearned;
    router.onTrigger = previousFired;
    router.onTriggerBegan = previousBegan;
    router.onTriggerEnded = previousEnded;

    recorder.detail = @"matching, the forms that may be stored, the mapper, both modes, the published key set";
}

#pragma mark - Voice

static void AKSelfTestRunVoice(AKSelfTestRecorder *recorder) {
    AKDictation *dictation = AKDictation.shared;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSString *categoryBefore = session.category;
    AKSelfTestOnMain(^{ [dictation cancel]; });
    AKSelfTestSleep(0.4);
    [recorder check:(dictation.state == AKDictationStateIdle) _:@"dictation starts idle"];
    [recorder check:(!dictation.listening) _:@"and not listening"];

    SFSpeechRecognizerAuthorizationStatus status = SFSpeechRecognizer.authorizationStatus;
    SFSpeechRecognizer *recognizer = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:@"en-US"]];
    BOOL onDevice = recognizer.supportsOnDeviceRecognition;
    // The app's own handler still receives every message: this wraps it rather than replacing it.
    void (^previous)(NSString *) = dictation.problemHandler;
    __block NSString *problem = nil;
    dictation.problemHandler = ^(NSString *message) { problem = message; if (previous) previous(message); };
    NSString *detail = @"";

    if (status == SFSpeechRecognizerAuthorizationStatusAuthorized && onDevice) {
        // The real path: the real recogniser, on-device recognition only, and the audio session
        // the feature actually takes. A real voice is the one thing missing here, not the code
        // path. The permission callback and the engine start are both asynchronous, so this
        // waits on the app's own state rather than for a fixed time.
        AKSelfTestOnMain(^{ [dictation begin]; });
        for (NSUInteger slice = 0; slice < 100 && dictation.state == AKDictationStateAuthorizing; slice++) {
            AKSelfTestSleep(0.1);
        }
        if (dictation.listening) {
            // `listening` is the app's own record that it got as far as opening the microphone,
            // and this is the operating system's corroboration of it.
            [recorder check:AKSelfTestIsRecordingCategory(session.category) _:@"the microphone is opened for a session started for real"];
            // Hold it long enough for audio to actually arrive, and say what arrived. The check above
            // only proves the session looks right; it passed for months over a microphone that was
            // delivering nothing. A live microphone in a quiet room still has a noise floor, so exactly
            // zero across a second and a half is not a quiet room - it is a microphone that is not
            // reaching us, and it is the difference between a recogniser that fails and a session that
            // was never wrong.
            AKSelfTestSleep(1.5);
            [recorder check:AKSelfTestIsRecordingCategory(session.category) _:@"and it is still recording, not taken away mid-hold"];
            NSString *categoryWhileHolding = session.category;
            // The capture is stopped before the peak is read. The audio goes to a file and the number is
            // read back from it, so it describes what the microphone delivered rather than what a
            // consumer of the stream saw. Cancel measures as well as finish, because a diagnostic that
            // only works on the happy path cannot diagnose the unhappy one.
            AKSelfTestOnMain(^{ [dictation cancel]; });
            AKSelfTestSleep(0.6);
            double decibels = AKVoiceLoudestDecibels();
            WKLog("selftest", @"selftest: held the microphone for 1.5 seconds; peak %.1f dBFS while the session was %@",
                  decibels, categoryWhileHolding);
            // -120 dBFS is what a silent input meters at, and it is 0.000001 linear - so a check for
            // "greater than zero" passes on silence, which is what this test did before. A room measures
            // -50 to -70 dBFS, so below -70 is the microphone not reaching the app.
            [recorder check:(decibels > -70.0) _:[NSString stringWithFormat:
                @"the microphone delivers more than digital silence (peak %.1f dBFS)", decibels]];
            [recorder check:(dictation.state == AKDictationStateIdle) _:@"cancelling ends the session"];
            [recorder check:(!dictation.listening) _:@"and closes the microphone"];
            [recorder check:[session.category isEqualToString:categoryBefore] _:@"and puts the audio session back as it was"];
            detail = [NSString stringWithFormat:@"speech=authorized on-device=1, session=record-then-restored, peak=%.1f dBFS", decibels];
        } else {
            // It did not open. On a device where it does not, the app must either say why or be
            // visibly still waiting on the permission callback - doing neither, silently, is the
            // fault this checks for. What would be worse, a session left open, is what the check
            // at the end of this method covers. Reporting a device that cannot open a session as
            // a failure would be blaming the wrong layer, which is why the verdict says which
            // state it reached.
            [recorder check:(problem.length > 0 || dictation.state == AKDictationStateAuthorizing)
                        _:[NSString stringWithFormat:@"a session that does not open is explained, or visibly still waiting on permission (state=%ld, problem=%@)",
                           (long)dictation.state, problem ?: @"none"]];
            [recorder check:[session.category isEqualToString:categoryBefore] _:@"and nothing was taken from the audio session"];
            detail = [NSString stringWithFormat:@"speech=authorized on-device=%d, session did not open: state=%ld, %@",
                      (int)onDevice, (long)dictation.state, problem ?: @"no reason given"];
        }
    } else if (status == SFSpeechRecognizerAuthorizationStatusNotDetermined) {
        // Permission has never been asked for. Asking now would raise a prompt with nobody in
        // front of the iPad, so the checks are the ones that hold without any session at all.
        [recorder check:(dictation.state == AKDictationStateIdle) _:@"with permission never asked for, nothing starts"];
        [recorder check:(!dictation.listening) _:@"and no microphone is taken"];
        [recorder check:[session.category isEqualToString:categoryBefore] _:@"and the audio session is untouched"];
        detail = @"speech=not-asked, nothing opened: a real voice is still the one thing missing";
    } else {
        // Refused or restricted. The app must say so and open nothing.
        AKSelfTestOnMain(^{ [dictation begin]; });
        AKSelfTestSleep(0.8);
        [recorder check:(dictation.state == AKDictationStateIdle) _:@"a refused permission leaves dictation idle"];
        [recorder check:(!dictation.listening) _:@"with the microphone closed"];
        [recorder check:[session.category isEqualToString:categoryBefore] _:@"and the audio session untouched"];
        [recorder check:(problem.length > 0) _:@"and the user is told why, rather than nothing happening"];
        detail = @"speech=refused, refused before anything was opened";
    }
    // Whatever happened above, this is the invariant the whole feature exists to keep.
    [recorder check:(!AKSelfTestIsRecordingCategory(session.category)) _:@"it is not left recording"];
    if (!onDevice) WKLog("selftest", @"note: this device reports no on-device recognition");
    recorder.detail = detail;
    dictation.problemHandler = previous;
}

#pragma mark - A bare recorder

// A bare recorder, with none of this app's audio code in the path.
//
// The coordinator has been in the path of every measurement made during this fault, so a test that
// asks the coordinator for the session cannot tell whether the coordinator is why the microphone
// arrives silent. This takes the session by hand, the way the documentation does it, and records with
// nothing between the microphone and AVFoundation. It runs only under --selftest=mic and cannot be
// reached from the UI; check_layers.sh names it as its single exemption for that reason.
// One capture with nothing but AVFoundation in the path, returning its peak in dBFS.
static float AKSelfTestRecordOnce(NSDictionary *settings, NSString *label, AVAudioSession *session) {
    NSError *error = nil;
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"wolkaraforever-mic-%@.wav", label]]];
    [[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
    AVAudioRecorder *bare = [[AVAudioRecorder alloc] initWithURL:url settings:settings error:&error];
    if (!bare) {
        WKLog("selftest", @"mic: %@ could not be created: %@", label, error.localizedDescription);
        return -160.0f;
    }
    bare.meteringEnabled = YES;
    if (![bare record]) {
        WKLog("selftest", @"mic: %@ would not start", label);
        return -160.0f;
    }
    AKSelfTestSleep(1.2);
    [bare updateMeters];
    float decibels = [bare peakPowerForChannel:0];
    NSTimeInterval seconds = bare.currentTime;
    [bare stop];
    WKLog("selftest", @"mic: %@ captured %.2fs, peak %.1f dBFS (session %@)",
          label, seconds, decibels, session.category);
    return decibels;
}

static void AKSelfTestRunMic(AKSelfTestRecorder *recorder) {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSError *error = nil;

    WKLog("selftest", @"mic: permission=%ld input_available=%d other_audio=%d category=%@",
          (long)session.recordPermission, (int)session.isInputAvailable,
          (int)session.isOtherAudioPlaying, session.category);
    [recorder check:(session.recordPermission == AVAudioSessionRecordPermissionGranted)
                  _:@"the microphone permission is granted"];

    [recorder check:[session setCategory:AVAudioSessionCategoryRecord
                                    mode:AVAudioSessionModeDefault
                                 options:0 error:&error]
                  _:[NSString stringWithFormat:@"the record category is taken: %@", error.localizedDescription]];
    error = nil;
    [recorder check:[session setActive:YES error:&error]
                  _:[NSString stringWithFormat:@"and the session activates: %@", error.localizedDescription]];
    [recorder check:(session.isInputAvailable) _:@"input is available after activation"];

    // 16-bit integer LPCM: the same settings the dictation path uses, and for the same reason - 32-bit
    // float gives a recorder that starts, reports success, and writes a file with no audio in it.
    NSDictionary *settings = @{
        AVFormatIDKey: @(kAudioFormatLinearPCM),
        AVSampleRateKey: @(48000.0),
        AVNumberOfChannelsKey: @(1),
        AVLinearPCMBitDepthKey: @(16),
        AVLinearPCMIsFloatKey: @NO,
        AVLinearPCMIsBigEndianKey: @NO,
    };

    // Three captures in one process, differing only in whether the session was ever released:
    //   1. straight after activation             - the state every dictation is in since 2026-10-17 13:34
    //   2. again, with the session never released - the state the working build left behind
    //   3. after a release and a fresh activation - to show it is the release and not the first use
    float cold = AKSelfTestRecordOnce(settings, @"after-activation", session);
    float warm = AKSelfTestRecordOnce(settings, @"session-never-released", session);
    [session setActive:NO error:NULL];
    AKSelfTestSleep(0.4);
    [session setCategory:AVAudioSessionCategoryRecord mode:AVAudioSessionModeDefault options:0 error:NULL];
    [session setActive:YES error:NULL];
    AKSelfTestSleep(0.4);
    float reopened = AKSelfTestRecordOnce(settings, @"after-release", session);

    WKLog("selftest", @"mic: cold %.1f dBFS, warm %.1f dBFS, reopened %.1f dBFS", cold, warm, reopened);
    [recorder check:(cold > -70.0 || warm > -70.0 || reopened > -70.0) _:[NSString stringWithFormat:
        @"a bare recorder hears the microphone (cold %.1f, warm %.1f, reopened %.1f dBFS)",
        cold, warm, reopened]];

    error = nil;
    [session setActive:NO error:&error];
}

#pragma mark - Entry

// The check the crash of 2026-10-21 needed, and the one part of that path a self-test can
// check without a person speaking: the object registered as the game's text input must
// answer the two selectors dictation sends it. It was registered as AKKeyboardTextView, the
// draft editor, which answers neither, so the first transcript into the game aborted the app
// with "-[AKKeyboardTextView touchInsertText:]: unrecognized selector".
//
// Nothing is typed and nothing in the game is touched: the registered object is asked what
// it is, and answers. Run it with `--local-game-startup`, because the target exists only
// once the guest's host view has been created.
static void AKSelfTestRunDictationTarget(AKSelfTestRecorder *recorder) {
    __block UIView *target = nil;
    for (NSUInteger slice = 0; slice < 300 && !target; slice++) {
        AKSelfTestOnMain(^{ target = AKDictation.gameTextTarget; });
        if (!target) AKSelfTestSleep(0.1);
    }
    if (!target) {
        recorder.detail = @"no guest, so no text target";
        WKLog("selftest", @"no text target was registered in 30s; this check needs --local-game-startup");
        [recorder check:NO _:@"<a running guest registered a text target for dictation>"];
        return;
    }
    WKLog("selftest", @"the registered text target is %@", NSStringFromClass(target.class));
    recorder.detail = [NSString stringWithFormat:@"%@ answers both selectors", NSStringFromClass(target.class)];
    [recorder check:[target respondsToSelector:NSSelectorFromString(@"touchInsertText:")]
                 _:@"<the registered text target takes typed words (touchInsertText:)> "];
    [recorder check:[target respondsToSelector:NSSelectorFromString(@"touchSpecialKey:characters:")]
                 _:@"<and keys (touchSpecialKey:characters:) for Return>"];
}

#pragma mark - The Forever UI rows, on the installation actually on the device

static NSString *AKSelfTestDocuments(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

// The Forever edition's working directory, where the launcher's rows would resolve it. Only the
// installed folder is needed here: this exercises the file operations themselves.
static NSString *AKSelfTestForeverDirectory(void) {
    NSString *documents = AKSelfTestDocuments();
    for (NSString *candidate in @[@"World of Warcraft/_forever_", @"_forever_"]) {
        NSString *path = [documents stringByAppendingPathComponent:candidate];
        BOOL directory = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory] && directory)
            return path;
    }
    return nil;
}

static NSString *AKSelfTestConfigPath(NSString *directory) {
    return [directory stringByAppendingPathComponent:@"WTF/Config.wtf"];
}

static NSString *AKSelfTestReadText(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSISOLatin1StringEncoding error:NULL];
}

// Deliberately a second, smaller parser: a test that reuses the code under test cannot catch a
// mistake in it.
static NSString *AKSelfTestCVarName(NSString *line) {
    NSMutableArray<NSString *> *tokens = [NSMutableArray new];
    for (NSString *token in [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet])
        if (token.length) [tokens addObject:token];
    if (tokens.count < 2 || ![tokens[0].uppercaseString isEqualToString:@"SET"]) return nil;
    return tokens[1];
}

static NSArray<NSString *> *AKSelfTestLines(NSString *text) {
    NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    if (lines.count && [lines.lastObject length] == 0) [lines removeLastObject];
    return lines;
}

static void AKSelfTestRunForeverUI(AKSelfTestRecorder *recorder) {
    NSString *directory = AKSelfTestForeverDirectory();
    [recorder check:directory != nil _:@"a Forever installation is present on this device"];
    if (!directory) return;
    NSString *configPath = AKSelfTestConfigPath(directory);
    NSString *before = AKSelfTestReadText(configPath);
    [recorder check:before.length > 0 _:@"its Config.wtf is readable"];
    if (!before.length) return;

    // --- backup
    NSError *error = nil;
    NSString *backup = [TKForeverUI createUIBackupInWorkingDirectory:directory edition:TKForeverUIEdition error:&error];
    [recorder check:backup.length > 0 _:[NSString stringWithFormat:@"backup created (%@)", error.localizedDescription ?: @"no name"]];
    if (!backup.length) return;
    [recorder check:[NSFileManager.defaultManager fileExistsAtPath:
        [directory stringByAppendingPathComponent:[@"WTF/Backups" stringByAppendingPathComponent:backup]]]
                 _:@"the backup is a file in WTF/Backups"];
    [recorder check:[[TKForeverUI newestUIBackupInWorkingDirectory:directory error:NULL] isEqual:backup]
                 _:@"it is the newest valid backup"];

    // --- reset removes graphics and keeps everything else
    error = nil;
    BOOL reset = [TKForeverUI resetGraphicsInWorkingDirectory:directory error:&error];
    [recorder check:reset _:[NSString stringWithFormat:@"reset ran (%@)", error.localizedDescription ?: @"ok"]];
    NSString *afterReset = AKSelfTestReadText(configPath);
    // The contract, stated exactly: the allowlist goes, every other byte stays. A graphics
    // CVar the allowlist does not name is preserved by design - the reset never guesses - so
    // the check is the allowlist's own set, not a name prefix. A prefix test ("gx…") reads
    // as stricter and is wrong in both directions: it fails on CVars the reset keeps on
    // purpose, which is what it did on this installation (measured 2026-10-22, 13/15).
    NSSet<NSString *> *allowlist = TKForeverUIGraphicsCVars();
    NSMutableSet<NSString *> *lowercaseAllowlist = [NSMutableSet new];
    for (NSString *name in allowlist) [lowercaseAllowlist addObject:name.lowercaseString];
    [recorder check:allowlist.count > 0 _:@"the reset has an explicit graphics allowlist"];
    NSMutableArray<NSString *> *expectedKept = [NSMutableArray new];
    NSUInteger removed = 0;
    for (NSString *line in AKSelfTestLines(before)) {
        NSString *name = AKSelfTestCVarName(line);
        if (name && [lowercaseAllowlist containsObject:name.lowercaseString]) removed++;
        else [expectedKept addObject:line];
    }
    NSUInteger leftovers = 0;
    for (NSString *line in AKSelfTestLines(afterReset)) {
        NSString *name = AKSelfTestCVarName(line);
        if (name && [lowercaseAllowlist containsObject:name.lowercaseString]) leftovers++;
    }
    [recorder check:removed > 0 _:@"this installation's Config.wtf carries graphics settings to reset"];
    [recorder check:leftovers == 0 _:@"no graphics CVar is left in Config.wtf"];
    [recorder check:[AKSelfTestLines(afterReset) isEqualToArray:expectedKept]
                 _:@"account, locale, audio, UI, input, gamepad, bindings and unknown settings are byte-identical"];

    // --- restore brings the whole UI back, which is also what leaves the device as it was
    error = nil;
    BOOL restored = [TKForeverUI restoreUIBackupNamed:backup inWorkingDirectory:directory
                                              edition:TKForeverUIEdition error:&error];
    [recorder check:restored _:[NSString stringWithFormat:@"restore ran (%@)", error.localizedDescription ?: @"ok"]];
    [recorder check:[AKSelfTestReadText(configPath) isEqual:before]
                 _:@"the restored Config.wtf is byte-identical to the original"];

    // --- the gamepad write adds exactly one answer and changes nothing else
    error = nil;
    BOOL gamepad = [TKForeverUI enableGamepadInWorkingDirectory:directory error:&error];
    [recorder check:gamepad _:[NSString stringWithFormat:@"gamepad write ran (%@)", error.localizedDescription ?: @"ok"]];
    NSString *afterGamepad = AKSelfTestReadText(configPath);
    NSUInteger assignments = 0;
    BOOL enabled = NO;
    NSMutableArray *expectedGamepad = [NSMutableArray new];
    for (NSString *line in AKSelfTestLines(afterGamepad)) {
        NSString *name = AKSelfTestCVarName(line);
        if ([name caseInsensitiveCompare:@"GamePadEnable"] == NSOrderedSame) {
            assignments++;
            enabled = [line containsString:@"\"1\""];
        } else {
            [expectedGamepad addObject:line];
        }
    }
    [recorder check:assignments == 1 && enabled _:@"exactly one GamePadEnable assignment, value 1"];
    NSMutableArray *originalNonGamepad = [NSMutableArray new];
    for (NSString *line in AKSelfTestLines(before))
        if ([AKSelfTestCVarName(line) caseInsensitiveCompare:@"GamePadEnable"] != NSOrderedSame)
            [originalNonGamepad addObject:line];
    [recorder check:[expectedGamepad isEqualToArray:originalNonGamepad]
                 _:@"no other Config.wtf line changed"];

    // Undo the gamepad write the same way, so the user's configuration is untouched.
    error = nil;
    [recorder check:[TKForeverUI restoreUIBackupNamed:backup inWorkingDirectory:directory
                                              edition:TKForeverUIEdition error:&error]
                 _:@"the final restore leaves the user's UI as it was"];

    // --- leave the overlay on and expanded so the in-game HUD can be seen on this device
    // What the user had is kept first, so the clean run below puts it back rather than
    // deciding for them: a test must not cost anyone a setting.
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id stored = [defaults objectForKey:@"WolkaraForeverTouchLayoutV1"];
    NSMutableDictionary *layout = [stored isKindOfClass:NSDictionary.class] ? [stored mutableCopy]
                                                                           : [NSMutableDictionary new];
    [defaults setObject:(layout[@"performanceOverlayEnabled"] ?: [NSNull null])
                 forKey:@"WolkaraForeverSelfTest.PriorOverlayEnabled"];
    for (NSString *key in @[@"WolkaraForeverPerformanceOverlayExpanded", @"WolkaraForeverPerformanceOverlayPosition"]) {
        [defaults setObject:([defaults objectForKey:key] ?: [NSNull null])
                     forKey:[@"WolkaraForeverSelfTest.Prior." stringByAppendingString:key]];
    }
    layout[@"performanceOverlayEnabled"] = @YES;
    [defaults setObject:layout forKey:@"WolkaraForeverTouchLayoutV1"];
    [defaults setBool:YES forKey:@"WolkaraForeverPerformanceOverlayExpanded"];
    [defaults setObject:@[@0.55, @0.35] forKey:@"WolkaraForeverPerformanceOverlayPosition"];
    NSDictionary *saved = [defaults objectForKey:@"WolkaraForeverTouchLayoutV1"];
    [recorder check:[saved[@"performanceOverlayEnabled"] boolValue]
                 _:@"the overlay preference is on in the shared layout store"];

    recorder.detail = [NSString stringWithFormat:@"backup, reset, restore and gamepad on the real installation; overlay left on for the HUD check (backup %@)", backup];
}

static void AKSelfTestRunForeverUIClean(AKSelfTestRecorder *recorder) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // Put back exactly what the user had, including "nothing at all".
    id priorOverlay = [defaults objectForKey:@"WolkaraForeverSelfTest.PriorOverlayEnabled"];
    id stored = [defaults objectForKey:@"WolkaraForeverTouchLayoutV1"];
    if ([stored isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *layout = [stored mutableCopy];
        if ([priorOverlay isKindOfClass:NSNumber.class]) layout[@"performanceOverlayEnabled"] = priorOverlay;
        else [layout removeObjectForKey:@"performanceOverlayEnabled"];
        [defaults setObject:layout forKey:@"WolkaraForeverTouchLayoutV1"];
    }
    [defaults removeObjectForKey:@"WolkaraForeverSelfTest.PriorOverlayEnabled"];
    for (NSString *key in @[@"WolkaraForeverPerformanceOverlayExpanded", @"WolkaraForeverPerformanceOverlayPosition"]) {
        NSString *scratch = [@"WolkaraForeverSelfTest.Prior." stringByAppendingString:key];
        id prior = [defaults objectForKey:scratch];
        if (prior && ![prior isKindOfClass:NSNull.class]) [defaults setObject:prior forKey:key];
        else [defaults removeObjectForKey:key];
        [defaults removeObjectForKey:scratch];
    }
    NSDictionary *saved = [defaults objectForKey:@"WolkaraForeverTouchLayoutV1"];
    BOOL restored = priorOverlay && ![priorOverlay isKindOfClass:NSNull.class]
        ? [saved[@"performanceOverlayEnabled"] boolValue] == [priorOverlay boolValue]
        : saved[@"performanceOverlayEnabled"] == nil;
    [recorder check:restored _:@"the overlay preference is what the user had before the test"];
    recorder.detail = @"the overlay preference and the HUD position are the user's own again";
}

static void AKSelfTestLogVerdict(AKSelfTestRecorder *recorder, NSString *name) {    if (recorder.firstFailure) {
        WKLog("selftest", @"selftest: %@ FAIL %lu/%lu checks: %@",
              name, (unsigned long)recorder.passed, (unsigned long)recorder.total, recorder.firstFailure);
        return;
    }
    WKLog("selftest", @"selftest: %@ PASS %lu/%lu checks (%@)", name,
          (unsigned long)recorder.passed, (unsigned long)recorder.total, recorder.detail);
}

// The stored CurseForge key and the page it feeds. It went missing when SelfTest.m was
// rewritten wholesale and its dispatch entries went with the code: the names stayed in this
// file, the branches that answer them did not, so `--selftest=curseforge` would have reported
// the name as unknown while looking like it had run. Restored, with the checks it had.
static void AKSelfTestRunCurseForge(AKSelfTestRecorder *recorder) {
    TKAddonCredentialStore *store = [TKAddonCredentialStore new];
    NSError *error = nil;
    NSString *key = [store curseForgeKey:&error];
    if (!key.length) {
        [recorder check:NO _:@"a CurseForge key is stored in the Keychain"];
        WKLog("selftest", @"no CurseForge key is stored (%@)", error.localizedDescription ?: @"none");
        recorder.detail = @"no key stored";
        return;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    NSData *bytes = [key dataUsingEncoding:NSUTF8StringEncoding];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    NSMutableString *hash = [NSMutableString new];
    for (NSUInteger i = 0; i < 8; i++) [hash appendFormat:@"%02x", digest[i]];
    BOOL coreShape = [key hasPrefix:@"$2a$"];
    WKLog("selftest", @"stored key length=%lu coreShape=%d sha256=%@",
          (unsigned long)key.length, coreShape ? 1 : 0, hash);
    [recorder check:coreShape _:@"the stored key has CurseForge's Core API key shape"];
    [recorder check:![key hasPrefix:@"cfc_pat_"] _:@"the stored key is not an upload token"];

    TKCurseForgeClient *client = [[TKCurseForgeClient alloc] initWithAPIKey:key];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSError *requestError = nil;
    __block NSUInteger projects = 0;
    __block NSDictionary *first = nil;
    __block NSArray *found = nil;
    // The search endpoint is authenticated (the categories list is not), so it is
    // the one that says whether this key is actually accepted.
    [client browseModsWithQuery:@"wow" sortField:2 sortOrder:@"desc" categoryID:nil
                    gameVersion:@"1.60.1" classID:nil index:0
                     completion:^(id value, NSError *failure) {
        requestError = failure;
        if ([value isKindOfClass:NSDictionary.class] && [value[@"data"] isKindOfClass:NSArray.class]) {
            NSArray *data = value[@"data"];
            projects = [data count];
            found = [data copy];
            first = [data.firstObject isKindOfClass:NSDictionary.class] ? data.firstObject : nil;
        }
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
    [recorder check:requestError == nil && projects > 0
                 _:@"CurseForge accepts the stored key (authenticated search)"];
    if (requestError)
        WKLog("selftest", @"CurseForge search failed: %@", requestError.localizedDescription);
    // What the browser draws: artwork, metadata and a file for this version.
    NSDictionary *logo = [first[@"logo"] isKindOfClass:NSDictionary.class] ? first[@"logo"] : nil;
    NSString *logoURL = [logo[@"thumbnailUrl"] isKindOfClass:NSString.class] ? logo[@"thumbnailUrl"] : nil;
    [recorder check:logoURL.length > 0 _:@"the first project carries artwork"];
    NSArray *authors = [first[@"authors"] isKindOfClass:NSArray.class] ? first[@"authors"] : @[];
    NSArray *categories = [first[@"categories"] isKindOfClass:NSArray.class] ? first[@"categories"] : @[];
    [recorder check:authors.count > 0 && categories.count > 0 _:@"the first project carries author and category"];
    NSArray *files = [first[@"latestFiles"] isKindOfClass:NSArray.class] ? first[@"latestFiles"] : @[];
    BOOL compatible = NO;
    for (NSDictionary *file in files) {
        if (![file isKindOfClass:NSDictionary.class] || ![file[@"isAvailable"] boolValue]) continue;
        if ([file[@"gameVersions"] isKindOfClass:NSArray.class] && [file[@"gameVersions"] containsObject:@"1.60.1"]) {
            compatible = YES; break;
        }
    }
    [recorder check:compatible _:@"the first project has an available 1.60.1 file"];

    // The install path itself, hop by hop, across several projects.
    //
    // Browsing only proves the key is accepted on /mods/search; two more requests stand between a
    // tap on Install and an archive on disk. The first run of this (2026-10-22) found that the
    // file list answers and /download-url then refuses with a 403 that used to be reported as
    // "the key was rejected" - so the walk covers enough projects to say whether that refusal is
    // one project or the whole endpoint, and it uses the file's own `downloadUrl` when the API
    // supplies one, because that field is the documented way to download without asking again.
    NSUInteger attempted = 0, refused = 0;
    NSMutableArray<NSString *> *candidateURLs = [NSMutableArray array];
    NSNumber *installedMod = nil;
    for (NSDictionary *entry in found) {
        if (attempted >= 6 || candidateURLs.count >= 3) break;
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSNumber *modID = [entry[@"id"] isKindOfClass:NSNumber.class] ? entry[@"id"] : nil;
        if (!modID) continue;
        __block NSDictionary *listed = nil;
        __block NSError *listError = nil;
        dispatch_semaphore_t hop = dispatch_semaphore_create(0);
        [client latestFileForModID:modID gameVersion:@"1.60.1"
                        completion:^(NSDictionary *file, NSError *failure) {
            listed = file; listError = failure; dispatch_semaphore_signal(hop);
        }];
        dispatch_semaphore_wait(hop, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
        if (!listed[@"id"]) continue;
        attempted++;
        WKLog("selftest", @"install hop 1/2 GET /mods/%@/files -> file %@%@", modID, listed[@"id"],
              listError ? [@" - " stringByAppendingString:listError.localizedDescription] : @"");
        // The file record carries the URL when the author allows API distribution; asking the
        // download-url endpoint for it then is a request that can only fail.
        NSString *carried = [listed[@"downloadUrl"] isKindOfClass:NSString.class] ? listed[@"downloadUrl"] : nil;
        if (carried.length) {
            WKLog("selftest", @"install hop 2/2 %@ carries its own download URL", modID);
            [candidateURLs addObject:carried];
            if (!installedMod) installedMod = modID;
            continue;
        }
        __block NSString *url = nil;
        __block NSError *urlError = nil;
        hop = dispatch_semaphore_create(0);
        [client downloadURLForModID:modID fileID:listed[@"id"]
                         completion:^(NSString *value, NSError *failure) {
            url = value; urlError = failure; dispatch_semaphore_signal(hop);
        }];
        dispatch_semaphore_wait(hop, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
        WKLog("selftest", @"install hop 2/2 GET /mods/%@/files/%@/download-url -> %@%@", modID,
              listed[@"id"], url ?: @"no URL",
              urlError ? [@" - " stringByAppendingString:urlError.localizedDescription] : @"");
        if (url.length) { [candidateURLs addObject:url]; if (!installedMod) installedMod = modID; }
        else refused++;
    }
    WKLog("selftest", @"install path: %lu project(s) asked, %lu refused, %@",
          (unsigned long)attempted, (unsigned long)refused,
          installedMod ? [NSString stringWithFormat:@"project %@ downloadable", installedMod] : @"nothing downloadable");
    [recorder check:installedMod != nil _:@"a project from the search can be downloaded"];

    // The CDN, asked three ways: exactly as the app asks (credential and Range), without the
    // credential, and as a plain GET. The first run of this got a 404 for a URL the API had just
    // handed over, which says nothing about why - and "the CDN refuses the archive" is not a
    // finding, it is the absence of one. Each shape is logged, so the answer names its cause.
    __block NSInteger cdnStatus = 0;
    __block NSString *cdnShape = @"not asked";
    for (NSString *candidate in candidateURLs) {
        for (NSNumber *shape in @[@0, @1, @2]) {
            NSError *assetError = nil;
            NSMutableURLRequest *request = nil;
            // Shape 0 is the app's own download request, byte for byte. The first version of this
            // probe asked with a Range header and got a 404 three times over, which read as "the
            // CDN refuses the archive" until the shapes were separated: Range alone was enough to
            // make CloudFront answer 404 for 25 MB of perfectly good file.
            if (shape.integerValue == 0 || shape.integerValue == 2) {
                request = [[client assetRequestForURL:candidate error:&assetError] mutableCopy];
                if (!request) { WKLog("selftest", @"CDN: the URL is not on an approved host: %@", candidate); break; }
                if (shape.integerValue == 2) [request setValue:@"bytes=0-511" forHTTPHeaderField:@"Range"];
            } else {
                request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:candidate]];
            }
            __block NSInteger status = 0;
            __block NSUInteger bytes = 0;
            dispatch_semaphore_t hop = dispatch_semaphore_create(0);
            NSURLSessionDataTask *probe = [[NSURLSession sharedSession] dataTaskWithRequest:request
                completionHandler:^(NSData *data, NSURLResponse *response, NSError *failure) {
                    status = [response isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)response statusCode] : 0;
                    bytes = data.length;
                    if (failure) WKLog("selftest", @"CDN transport error: %@", failure.localizedDescription);
                    dispatch_semaphore_signal(hop);
                }];
            [probe resume];
            dispatch_semaphore_wait(hop, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
            NSString *name = shape.integerValue == 0 ? @"as the app asks (key, no Range)"
                           : shape.integerValue == 1 ? @"no credential, plain GET" : @"key + Range";
            WKLog("selftest", @"install hop 3/3 GET %@ %@ -> HTTP %ld, %lu bytes",
                  [NSURL URLWithString:candidate].host, name, (long)status, (unsigned long)bytes);
            if (status == 200 || status == 206) { cdnStatus = status; cdnShape = name; }
        }
        if (cdnStatus) break;
    }
    [recorder check:cdnStatus == 200 || cdnStatus == 206 _:@"the CDN serves an archive for one of them"];

    recorder.detail = [NSString stringWithFormat:@"stored key sha256 %@, %lu projects, %lu of %lu downloadable, CDN %@",
                       hash, (unsigned long)projects, (unsigned long)(attempted - refused),
                       (unsigned long)attempted,
                       cdnStatus ? [NSString stringWithFormat:@"HTTP %ld (%@)", (long)cdnStatus, cdnShape] : @"served nothing"];
}

// The recogniser, over a known recording.
//
// Voice has never had a check that the *recognition* half produces words: the device self-tests
// covered the session, the mapping and the delivery target, and the only evidence that anything was
// transcribed was a person reading a chat box. On 2026-10-22 a live hold metered -24.8 dBFS and the
// recogniser answered "No speech detected" 0.3s later, and there was nothing to compare it against.
// This runs the same request the app makes over Documents/dictation-probe.wav and asserts the words
// in it come back.
static void AKSelfTestRunSpeechFile(AKSelfTestRecorder *recorder) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/dictation-probe.wav"];
    BOOL present = [[NSFileManager defaultManager] fileExistsAtPath:path];
    [recorder check:present _:@"a probe recording is in Documents/dictation-probe.wav"];
    if (!present) { recorder.detail = @"no probe recording"; return; }
    __block NSString *heard = nil;
    __block NSError *problem = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    AKRecogniseDictationFile([NSURL fileURLWithPath:path], ^(NSString *text, NSError *error) {
        heard = text; problem = error; dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC)) != 0) {
        WKLog("selftest", @"speech-file: no answer within 40s");
        [recorder check:NO _:@"the recogniser answers within 40 seconds"];
        recorder.detail = @"no answer";
        return;
    }
    WKLog("selftest", @"speech-file: heard \"%@\"%@@", heard ?: @"",
          problem ? [NSString stringWithFormat:@" - %@", problem.localizedDescription] : @"");
    [recorder check:problem == nil _:@"the recogniser did not refuse the recording"];
    [recorder check:[heard.lowercaseString containsString:@"fox"]
                 _:@"it heard the known sentence in the recording"];
    recorder.detail = [NSString stringWithFormat:@"heard %lu characters", (unsigned long)heard.length];
}

#pragma mark - Every control on the home page, pressed on this device

// The matrix can install, launch, read the log and stop the app, but it cannot press a button;
// this presses the launcher's own, on the installed build, and keeps a picture of what each
// press produced in Documents/qa/. That is the difference between "the fixture says the page is
// wired" and "the app on this iPad opened its sheet when I asked it to".
//
// Rows whose press leaves the app, spends the user's data, or writes the user's own files are
// named with the reason rather than pressed. None of them is uncovered: the simulator fixture
// presses every one, and `forever-ui` writes and restores the user's configuration and both
// switches on this device. A skip with a reason and a pointer is evidence; a silent skip is not.
typedef NS_ENUM(NSInteger, AKSelfTestControlExpect) {
    AKSelfTestControlOpensSheet,
    AKSelfTestControlOpensPage,
    AKSelfTestControlStaysUp,
};

struct AKSelfTestControl {
    __unsafe_unretained NSString *identifier;
    AKSelfTestControlExpect expectation;
    __unsafe_unretained NSString *what;
};

static const struct AKSelfTestControl AKSelfTestControlTable[] = {
    {@"wow.refresh",                   AKSelfTestControlStaysUp,    @"Refresh checks the installation and the page stays up"},
    {@"wow.settings",                  AKSelfTestControlOpensSheet, @"the settings button opens its sheet"},
    {@"wow.edition",                   AKSelfTestControlOpensSheet, @"the game edition row opens the edition list"},
    {@"wow.preferences",               AKSelfTestControlOpensSheet, @"Download preferences opens its sheet"},
    {@"wow.language",                  AKSelfTestControlOpensSheet, @"the app language row opens the language list"},
    {@"wow.addons.manage",             AKSelfTestControlOpensPage,  @"the Add-On Manager row opens that page"},
    {@"wow.addons.macEver",            AKSelfTestControlOpensPage,  @"the recommended add-ons row opens the Add-On Manager"},
    {@"wow.voice",                     AKSelfTestControlOpensPage,  @"the dictation row opens its page"},
    {@"wow.voice.test",                AKSelfTestControlOpensPage,  @"the dictation test row opens its test page"},
    {@"wow.touchpad",                  AKSelfTestControlOpensPage,  @"the controller touchpad row opens its configuration"},
    {@"wow.performance.deviceProfile", AKSelfTestControlOpensSheet, @"Device profile opens its sheet"},
    {@"wow.performance.renderProfile", AKSelfTestControlOpensSheet, @"Render profile opens its sheet"},
    {@"wow.performance.batterySaver", AKSelfTestControlOpensPage, @"Battery Saver options opens their page"},
    {@"wow.launcher.interfaceMode",    AKSelfTestControlOpensSheet, @"Interface Mode opens its sheet"},
    {@"wow.launcher.interfaceSetup",   AKSelfTestControlOpensSheet, @"Controller Layout opens its sheet"},
};

static const struct { __unsafe_unretained NSString *identifier; __unsafe_unretained NSString *why; } AKSelfTestControlsDeferred[] = {
    {@"wow.primary",                    @"it starts the download or launches the client, which the matrix and COMPATIBILITY.md own"},
    {@"wow.permissions",                @"it leaves the app for this app's page in Settings, which a test cannot come back from"},
    {@"wow.addons.directory",           @"it opens the system document browser, which a test cannot dismiss for itself"},
    {@"wow.performance.settingsFolder", @"it leaves the app for the Files browser"},
    {@"wow.performance.backup",         @"forever-ui writes and restores the user's own configuration on this device"},
    {@"wow.performance.restore",        @"forever-ui writes and restores the user's own configuration on this device"},
    {@"wow.performance.reset",          @"forever-ui writes and restores the user's own configuration on this device"},
    {@"wow.performance.gamepad",        @"forever-ui writes the game's own UI configuration and puts it back"},
    {@"wow.performance.batterySaverMode", @"it stores a pacing choice that applies to the next launch"},
    {@"wow.diagnostics",                @"the Diagnostics page runs probes of its own; the fixture presses it and the matrix reads its log"},
};

// The home page, found by selector on the connected scene; defined with the Render profile checks
// below, and declared here because the control walk starts before it in this file.
static TKWoWViewController *AKSelfTestHomePage(void);

static UIView *AKSelfTestFindView(UIView *root, NSString *identifier) {    if ([root.accessibilityIdentifier isEqual:identifier]) return root;
    for (UIView *child in root.subviews) {
        UIView *found = AKSelfTestFindView(child, identifier);
        if (found) return found;
    }
    return nil;
}

// Bar buttons are not in the view tree, so they are looked for where UIKit keeps them.
static id AKSelfTestControlFor(UIViewController *page, NSString *identifier) {
    for (id item in @[page.navigationItem.leftBarButtonItem ?: NSNull.null,
                      page.navigationItem.rightBarButtonItem ?: NSNull.null]) {
        if ([item isKindOfClass:UIBarButtonItem.class] &&
            [((UIBarButtonItem *)item).accessibilityIdentifier isEqual:identifier]) return item;
    }
    return AKSelfTestFindView(page.view, identifier);
}

static BOOL AKSelfTestPressControl(id control) {
    if ([control isKindOfClass:UIBarButtonItem.class]) {
        UIBarButtonItem *item = (UIBarButtonItem *)control;
        if (!item.target || !item.action || ![item.target respondsToSelector:item.action]) return NO;
        IMP implementation = [item.target methodForSelector:item.action];
        ((void (*)(id, SEL))implementation)(item.target, item.action);
        return YES;
    }
    if ([control isKindOfClass:UIControl.class]) {
        [(UIControl *)control sendActionsForControlEvents:UIControlEventTouchUpInside];
        return YES;
    }
    return NO;
}

// A picture of what the press produced, in the app's own Documents so devicectl can copy it off.
static BOOL AKSelfTestWriteSnapshot(UIView *view, NSString *path) {
    if (!view || view.bounds.size.width < 1 || view.bounds.size.height < 1) return NO;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size format:format];
    UIImage *image = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [view drawViewHierarchyInRect:view.bounds afterScreenUpdates:YES];
    }];
    NSData *png = UIImagePNGRepresentation(image);
    return png && [png writeToFile:path atomically:YES];
}

static UIView *AKSelfTestTopView(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) return window;
    }
    return AKSelfTestHomePage().view;
}

@interface AKSelfTestControlWalk : NSObject
@property (nonatomic, strong) AKSelfTestRecorder *recorder;
@property (nonatomic) NSUInteger index;
@property (nonatomic) NSUInteger attempts;
@property (nonatomic, copy) NSString *directory;
@property (nonatomic) BOOL overlayBefore;
@property (nonatomic, strong) NSDictionary *layoutBefore;
@end

// A record of where the walk has got to, and nothing else: the steps are free functions because
// each one ends by handing the next to the main queue.
@implementation AKSelfTestControlWalk
@end

static void AKSelfTestWalkStep(AKSelfTestControlWalk *walk);

// Everything a press can leave behind: a sheet, or a page pushed onto the same navigation stack.
// Both are put back, because a press on a covered page proves nothing about the page.
static void AKSelfTestUnwind(AKSelfTestControlWalk *walk, void (^then)(void)) {
    (void)walk;
    TKWoWViewController *page = AKSelfTestHomePage();
    if (!page) { then(); return; }
    if (page.presentedViewController) {
        [page dismissViewControllerAnimated:NO completion:^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), then);
        }];
        return;
    }
    UINavigationController *navigation = page.navigationController;
    if (navigation && navigation.viewControllers.count > 1) {
        [navigation popToRootViewControllerAnimated:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), then);
        return;
    }
    then();
}

static void AKSelfTestWalkFinish(AKSelfTestControlWalk *walk) {
    // Nothing in the list above changes a stored value, and this puts back the one this walk
    // reads as a guard anyway, so a run that stops half-way still leaves the user's settings
    // exactly as it found them.
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (walk.layoutBefore) [defaults setObject:walk.layoutBefore forKey:@"WolkaraForeverTouchLayoutV1"];
    else [defaults removeObjectForKey:@"WolkaraForeverTouchLayoutV1"];
    NSMutableString *deferred = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(AKSelfTestControlsDeferred) / sizeof(AKSelfTestControlsDeferred[0]); i++) {
        if (i) [deferred appendString:@"; "];
        [deferred appendFormat:@"%@ not pressed here (%@)", AKSelfTestControlsDeferred[i].identifier,
                               AKSelfTestControlsDeferred[i].why];
    }
    WKLog("selftest", @"controls: %lu screenshot pair(s) in %@", (unsigned long)walk.index, walk.directory);
    WKLog("selftest", @"controls: %@", deferred);
    walk.recorder.detail = [NSString stringWithFormat:
        @"%lu controls pressed with a screenshot either side in Documents/qa/",
        (unsigned long)walk.index];
    AKSelfTestLogVerdict(walk.recorder, @"controls");
}

static void AKSelfTestWalkEvaluate(AKSelfTestControlWalk *walk, struct AKSelfTestControl control,
                                   NSString *identifier) {
    TKWoWViewController *page = AKSelfTestHomePage();
    BOOL sheet = page.presentedViewController != nil;
    BOOL pushed = page.navigationController.viewControllers.count > 1;
    BOOL outcome = NO;
    NSString *saw = @"nothing";
    switch (control.expectation) {
    case AKSelfTestControlOpensSheet: outcome = sheet; saw = sheet ? @"a sheet" : @"nothing"; break;
    case AKSelfTestControlOpensPage:  outcome = pushed; saw = pushed ? @"a page" : @"nothing"; break;
    case AKSelfTestControlStaysUp:    outcome = page != nil && !sheet && !pushed;
                                      saw = page ? @"the page still up" : @"the page gone"; break;
    }
    // The picture after the press, taken before anything is dismissed, so it shows what the
    // press produced rather than the page it went back to.
    NSString *after = [walk.directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%02lu-%@-after.png", (unsigned long)walk.index, identifier]];
    BOOL afterShot = AKSelfTestWriteSnapshot(AKSelfTestTopView(), after);
    [walk.recorder check:(outcome && afterShot)
                      _:[NSString stringWithFormat:@"%@: %@ (%@, %@)", identifier, control.what, saw,
                                  afterShot ? @"screenshot after the press" : @"no screenshot after the press"]];
    AKSelfTestUnwind(walk, ^{
        walk.index++;
        walk.attempts = 0;
        AKSelfTestWalkStep(walk);
    });
}

static void AKSelfTestWalkStep(AKSelfTestControlWalk *walk) {
    if (walk.index >= sizeof(AKSelfTestControlTable) / sizeof(AKSelfTestControlTable[0])) {
        AKSelfTestWalkFinish(walk);
        return;
    }
    struct AKSelfTestControl control = AKSelfTestControlTable[walk.index];
    TKWoWViewController *page = AKSelfTestHomePage();
    if (!page) {
        [walk.recorder check:NO _:@"the home page is up, so its controls can be pressed at all"];
        AKSelfTestWalkFinish(walk);
        return;
    }
    // A sheet, a pushed page, or an automatic check left by the previous press is waited for,
    // then put away, then the press is made - the page declines a row while it is busy, and a
    // decline says nothing about the row.
    BOOL covered = page.presentedViewController != nil ||
                   page.navigationController.viewControllers.count > 1 ||
                   [[page valueForKey:@"busy"] boolValue];
    if (covered && walk.attempts < 80) {
        walk.attempts++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            AKSelfTestUnwind(walk, ^{ AKSelfTestWalkStep(walk); });
        });
        return;
    }
    id found = AKSelfTestControlFor(page, control.identifier);
    if (!found) {
        [walk.recorder check:NO _:[NSString stringWithFormat:@"%@ is on the home page", control.identifier]];
        walk.index++;
        walk.attempts = 0;
        AKSelfTestWalkStep(walk);
        return;
    }
    NSString *identifier = control.identifier;
    NSString *before = [walk.directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%02lu-%@-before.png", (unsigned long)walk.index, identifier]];
    BOOL beforeShot = AKSelfTestWriteSnapshot(AKSelfTestTopView(), before);
    BOOL pressed = AKSelfTestPressControl(found);
    if (!pressed || !beforeShot) {
        [walk.recorder check:NO _:[NSString stringWithFormat:@"%@ could be pressed and photographed", identifier]];
        walk.index++;
        walk.attempts = 0;
        AKSelfTestWalkStep(walk);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AKSelfTestWalkEvaluate(walk, control, identifier);
    });
}

static void AKSelfTestRunControls(AKSelfTestRecorder *recorder) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *directory = [documents stringByAppendingPathComponent:@"qa"];
    [files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    // One run's pictures replace the last run's, so a copy off the device cannot mix two builds.
    [files removeItemAtPath:directory error:NULL];
    [files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    AKSelfTestControlWalk *walk = [AKSelfTestControlWalk new];
    walk.recorder = recorder;
    walk.directory = directory;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    walk.layoutBefore = [defaults objectForKey:@"WolkaraForeverTouchLayoutV1"];
    AKSelfTestWalkStep(walk);
}

#pragma mark - The Render profile row, pressed on this device

// The row that ended the app. It builds its action sheet, gives it its own Cancel, and hands
// it to the presenter every sheet goes through - which added the shared Cancel as well. UIKit
// allows one action with the cancel style and raises from -[UIAlertController addAction:] on
// the second, synchronously, before anything is on screen, so the app died on the press.
//
// The device matrix can install the app, launch it, read its log and stop it, but it cannot
// press a row - so the app presses its own, which is what this file is for. Only the press:
// choosing a profile writes the user's graphics settings, and that path is `forever-ui`'s. The
// two checks at the end say the user's settings came out of this untouched.
@interface TKWoWViewController (AKSelfTestRenderProfile)
- (void)chooseRenderProfile;
- (void)chooseDeviceProfile;
// The name the page shows for the device it is running on; the automatic choice names it too.
- (NSString *)deviceProfileName;
@end

static NSString *const AKSelfTestHomePageKey = @"wowController";

// The launcher is the scene delegate's property, not the application delegate's, and this runs
// from the application delegate at launch - so it is looked for on whatever scene is connected,
// by selector, rather than by reaching through a class name that is main.m's business.
static TKWoWViewController *AKSelfTestHomePage(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        id delegate = ((UIWindowScene *)scene).delegate;
        if (![delegate respondsToSelector:NSSelectorFromString(AKSelfTestHomePageKey)]) continue;
        id candidate = [delegate valueForKey:AKSelfTestHomePageKey];
        if ([candidate isKindOfClass:TKWoWViewController.class]) return candidate;
    }
    return nil;
}

// The page presents through a helper that waits for a sheet already on screen to finish going
// away, so a presentation asked for inside another sheet's dismissal completion arrives a turn
// later. Reading presentedViewController on the next line therefore reports "no sheet" for a
// sheet that is on its way - which is exactly what this check did, on the device, the first
// time the second row was added to it.
static void AKSelfTestAwaitSheet(TKWoWViewController *page, NSInteger attempts,
                                 void (^then)(UIAlertController *sheet)) {
    UIViewController *presented = page.presentedViewController;
    if ([presented isKindOfClass:UIAlertController.class]) {
        then((UIAlertController *)presented);
        return;
    }
    if (attempts <= 0) { then(nil); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AKSelfTestAwaitSheet(page, attempts - 1, then);
    });
}

// The page declines every one of these rows while it is busy, and the automatic check that runs
// when the home page first appears can still be in flight when the first sheet closes. Pressing
// the second row at that moment declines it for a reason that has nothing to do with the row -
// which is what happened on the device, and the app's own log said so once the row logged it.
static void AKSelfTestAwaitIdle(TKWoWViewController *page, NSInteger attempts, void (^then)(void)) {
    if (![[page valueForKey:@"busy"] boolValue] || attempts <= 0) { then(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AKSelfTestAwaitIdle(page, attempts - 1, then);
    });
}

// The two rows the page gained, each pressed and read back. One stage each, because every step
// waits on something UIKit does a turn later: written as one function it was six blocks deep and
// read as though it had a bug, which is how a step that passed looked after a repair.
static void AKSelfTestDeviceProfileStage(AKSelfTestRecorder *recorder, TKWoWViewController *page,
                                         NSUserDefaults *defaults, id scaleBefore,
                                         NSString *directory, NSString *configBefore,
                                         NSUInteger qualities) {
    [page chooseDeviceProfile];
    AKSelfTestAwaitSheet(page, 20, ^(UIAlertController *sheet) {
        [recorder check:sheet != nil _:@"pressing Device profile opens its sheet too"];
        if (!sheet) {
            // Say why, rather than leaving the next person to guess: the row declines while the
            // page is busy, and the state it declined in is the answer.
            WKLog("selftest",
                  @"device profile: nothing presented (busy=%@ starting=%@ running=%@ "
                  @"sessionUsed=%@ button=%@ presented=%@)",
                  [page valueForKey:@"busy"], [page valueForKey:@"starting"],
                  [page valueForKey:@"running"], @(page.sessionUsed),
                  [page valueForKey:@"deviceProfileButton"] ? @"present" : @"nil",
                  NSStringFromClass(page.presentedViewController.class));
        }
        NSUInteger cancels = 0, choices = 0;
        BOOL namesThisDevice = NO;
        NSString *actual = page.deviceProfileName;
        for (UIAlertAction *action in sheet.actions) {
            if (action.style == UIAlertActionStyleCancel) cancels++;
            else if (action.title.length) {
                choices++;
                if (actual.length && [action.title containsString:actual]) namesThisDevice = YES;
            }
        }
        [recorder check:cancels == 1 _:@"that sheet also has exactly one cancel action"];
        [recorder check:choices >= 1 _:@"and it offers Automatic for the device it is on"];
        [recorder check:namesThisDevice _:@"the automatic choice names this device"];
        [page dismissViewControllerAnimated:NO completion:nil];

        // Neither row may touch the game's own settings: that is the whole reason they are a
        // different card from the backup/restore/reset rows.
        id scaleAfter = [defaults objectForKey:@"WolkaraForeverBackingScale"];
        [recorder check:(scaleBefore == nil && scaleAfter == nil) || [scaleBefore isEqual:scaleAfter]
                     _:@"pressing the rows writes no render scale of its own"];
        if (configBefore.length)
            [recorder check:[AKSelfTestReadText(AKSelfTestConfigPath(directory)) isEqual:configBefore]
                         _:@"and Config.wtf is byte for byte as it was"];

        recorder.detail = [NSString stringWithFormat:
            @"the Render profile row opened a sheet with %lu measured qualities and the device "
            @"profile row with %lu choices, both with one cancel action, the game's files "
            @"untouched, and the app still running",
            (unsigned long)qualities, (unsigned long)choices];
        AKSelfTestLogVerdict(recorder, AKSelfTestRenderProfile);
    });
}

static void AKSelfTestRenderProfileStage(AKSelfTestRecorder *recorder, TKWoWViewController *page,
                                         NSUserDefaults *defaults, id scaleBefore,
                                         NSString *directory, NSString *configBefore) {
    [page chooseRenderProfile];
    AKSelfTestAwaitSheet(page, 20, ^(UIAlertController *sheet) {
        [recorder check:sheet != nil
                     _:@"pressing Render profile opens a sheet instead of ending the app"];
        NSUInteger cancels = 0, qualities = 0;
        for (UIAlertAction *action in sheet.actions) {
            if (action.style == UIAlertActionStyleCancel) cancels++;
            else if (action.style == UIAlertActionStyleDefault && action.title.length) qualities++;
        }
        [recorder check:cancels == 1 _:@"the sheet has exactly one cancel action, which is what UIKit requires"];
        // Not a fixed number: the row offers the qualities this device was measured at and hides
        // the rest, so what has to be true is that there is something to choose.
        [recorder check:qualities >= 1 _:@"it offers the qualities this hardware was measured at"];
        [recorder check:sheet.title.length > 0 _:@"and it is titled, rather than blank"];

        // UIKit clears presentedViewController on the turn after the dismissal, so the next
        // stage runs from the completion, after the page has also had a turn to stop being busy.
        [page dismissViewControllerAnimated:NO completion:^{
            [recorder check:page.presentedViewController == nil _:@"the sheet closes again"];
            AKSelfTestAwaitIdle(page, 150, ^{
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    AKSelfTestDeviceProfileStage(recorder, page, defaults, scaleBefore,
                                                 directory, configBefore, qualities);
                });
            });
        }];
    });
}

// The row declines to open while the page is busy, and an automatic check is running for the
// first moment after launch, so this waits for the page rather than taking the first refusal as
// the answer. No check is recorded here, so a retry cannot count anything twice.
static void AKSelfTestRenderProfilePress(AKSelfTestRecorder *recorder, NSInteger attempts) {
    TKWoWViewController *page = AKSelfTestHomePage();
    BOOL onScreen = page != nil && page.view.window != nil;
    BOOL busy = onScreen && [[page valueForKey:@"busy"] boolValue];
    if ((!onScreen || busy) && attempts > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            AKSelfTestRenderProfilePress(recorder, attempts - 1);
        });
        return;
    }
    if (!onScreen) {
        // The page is built during launch and only reaches a window once the scene is up;
        // asking too early would fail this for a reason that has nothing to do with the row.
        [recorder check:NO _:@"the home page is on screen, so its rows can be pressed"];
        AKSelfTestLogVerdict(recorder, AKSelfTestRenderProfile);
        return;
    }

    // What the presses must not change. Read before, compared after.
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id scaleBefore = [defaults objectForKey:@"WolkaraForeverBackingScale"];
    NSString *directory = AKSelfTestForeverDirectory();
    NSString *configBefore = directory ? AKSelfTestReadText(AKSelfTestConfigPath(directory)) : nil;
    AKSelfTestRenderProfileStage(recorder, page, defaults, scaleBefore, directory, configBefore);
}

// The Add-ons page, built and laid out on the device.
//
// The store is pointed at a temporary directory, so this never reads or writes the iPad's own
// add-ons, never adopts a folder the user already had, and leaves nothing behind. What it does
// prove is the part a compile cannot: that the page's own controls exist, that a package row and
// the selection toolbar are built, and that nothing is drawn outside the table.
static UIView *AKSelfTestFind(UIView *view, NSString *identifier) {
    if ([view.accessibilityIdentifier isEqual:identifier]) return view;
    for (UIView *child in view.subviews) {
        UIView *found = AKSelfTestFind(child, identifier);
        if (found) return found;
    }
    return nil;
}

// The page's row action, its search field and the controls and menus a tap opens, driven the way
// a tap drives them. Nothing here installs, updates or removes anything: the checks read the page
// and change only its selection.
@interface TKWoWAddonManagerViewController (AKSelfTestAddonsPage)
- (void)startRowActionForRecord:(TKAddonRecord *)record;
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText;
- (void)selectAll;
- (void)clearSelection;
- (void)setSelectedIdentifier:(NSString *)identifier selected:(BOOL)selected;
- (void)updateToolbar;
- (UIMenu *)keyMenu;
- (UIMenu *)sortMenu;
- (UIMenu *)filterMenu;
- (UIMenu *)columnsMenu;
- (UIMenu *)installedSortMenu;
- (UIMenu *)installedFilterMenu;
- (void)fetchDiscover;
- (void)beginBrowse;
- (void)installMod:(NSDictionary *)projectEntry;
- (UIAlertController *)failedJobSheet:(TKAddonInstallJob *)job;
@end

static void AKSelfTestRunAddonsPage(AKSelfTestRecorder *recorder) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"selftest-addons"];
    [files removeItemAtPath:root error:NULL];
    NSString *addons = [root stringByAppendingPathComponent:@"Interface/AddOns"];
    NSString *folder = [addons stringByAppendingPathComponent:@"SelftestFixture"];
    [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSString stringWithFormat:@"## Title: Selftest Fixture\n## Version: 9.9\n## Interface: 11509\n"]
        writeToFile:[folder stringByAppendingPathComponent:@"SelftestFixture.toc"]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    // A second package, recorded as managed by this app, so the row's own actions can be
    // exercised. It is a fixture in a temporary directory: nothing on the iPad is read or
    // changed, and the folder and the manifest are removed at the end.
    NSString *ownedFolder = [addons stringByAppendingPathComponent:@"SelftestOwned"];
    [files createDirectoryAtPath:ownedFolder withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSString stringWithFormat:@"## Title: Selftest Owned\n## Version: 1\n## Interface: 16001\n"]
        writeToFile:[ownedFolder stringByAppendingPathComponent:@"SelftestOwned.toc"]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSDictionary *manifest = @{ @"format": @2, @"version": @1, @"packages": @[
        @{ @"identifier": @"SelftestOwned", @"uuid": @"selftest-owned", @"name": @"Selftest Owned",
           @"version": @"1", @"source": @"zip", @"folders": @[@"SelftestOwned"],
           @"pinned": @NO, @"disabled": @NO, @"tocInterface": @[@"16001"],
           @"compatibility": @"verified" } ] };
    NSData *manifestData = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:NULL];
    [manifestData writeToFile:[addons stringByAppendingPathComponent:@".wolkaraforever-addons.json"]
                   atomically:YES];

    TKWoWAddonManagerViewController *page =
        [[TKWoWAddonManagerViewController alloc] initWithAddOnsDirectory:addons edition:@"Forever"];
    UIView *view = page.view;                      // loads the page
    view.frame = CGRectMake(0, 0, 834, 1100);      // the iPad's portrait width
    [view layoutIfNeeded];
    [page.tableView layoutIfNeeded];

    [recorder check:view != nil _:@"the Add-ons page builds and lays out"];
    [recorder check:page.tableView.tableHeaderView.bounds.size.height > 100
                   _:@"its header is built, which is where the toolbar lives"];
    // The header spans the list and its panels sit inside it with equal margins. The header is
    // a table-header view created before the page has its final width, and UITableView keeps
    // the frame it was given, so it was narrower than the table and the edition panel hung past
    // the right edge - the ragged page measured in the simulator fixture on 2026-11-09. It is
    // geometry, so it is checked here too, on the installed build on the iPad.
    UIView *headerView = page.tableView.tableHeaderView;
    CGRect headerInTable = [headerView convertRect:headerView.bounds toView:page.tableView];
    UIView *editionPanel = headerView.subviews.firstObject;
    CGRect panelInTable = [editionPanel convertRect:editionPanel.bounds toView:page.tableView];
    CGFloat listWidth = CGRectGetWidth(page.tableView.bounds);
    CGFloat panelLeft = CGRectGetMinX(panelInTable);
    CGFloat panelRight = listWidth - CGRectGetMaxX(panelInTable);
    [recorder check:fabs(CGRectGetWidth(headerInTable) - listWidth) < 0.5
                   _:@"the header spans the list"];
    [recorder check:panelLeft >= 0 && panelRight >= 0
                   _:@"and its panels stay inside the list"];
    [recorder check:fabs(panelLeft - panelRight) < 0.5
                   _:@"inset equally on both sides"];
    [recorder check:AKSelfTestFind(view, @"wow.addons.sort") != nil &&
                   AKSelfTestFind(view, @"wow.addons.filters") != nil &&
                   AKSelfTestFind(view, @"wow.addons.columns") != nil
                    _:@"the Browse toolbar exists"];
    [recorder check:AKSelfTestFind(view, @"wow.addons.selectAll") != nil &&
                   AKSelfTestFind(view, @"wow.addons.clearSelection") != nil &&
                   AKSelfTestFind(view, @"wow.addons.updateSelected") != nil &&
                   AKSelfTestFind(view, @"wow.addons.updateAll") != nil
                    _:@"the selection toolbar exists"];
    [recorder check:AKSelfTestFind(view, @"wow.addons.refresh") != nil ||
                   page.navigationItem.rightBarButtonItems.count >= 2
                    _:@"the refresh control is on the bar"];

    // A folder the user already had is shown and is not adopted: no provider identity, not
    // managed, and unverified because its TOC names an older interface.
    // The store is private to the page; the fixture reaches it the same way, by name.
    TKAddonStore *store = [page valueForKey:@"store"];
    TKAddonRecord *fixture = nil;
    for (TKAddonRecord *record in store.records)
        if ([record.identifier isEqual:@"SelftestFixture"]) fixture = record;
    [recorder check:fixture != nil _:@"the existing folder is listed"];
    [recorder check:fixture != nil && !fixture.managed _:@"and is not managed"];
    [recorder check:fixture != nil && !fixture.providerUpdatable
                    _:@"and is not offered a provider update"];
    [recorder check:store.manifestFormat == 3 _:@"a format-2 manifest is migrated to format 3 on read"];

    // Removing a package is reachable: the row's own sheet offers it, and it is the destructive
    // action. Losing this route is what made "can I delete anything?" a real question, so it is
    // asserted rather than assumed.
    TKAddonRecord *owned = nil;
    for (TKAddonRecord *record in store.records)
        if ([record.identifier isEqual:@"SelftestOwned"]) owned = record;
    [recorder check:owned != nil && owned.managed _:@"the package this app recorded is managed"];
    UIAlertController *manage = owned ? [page manageSheetForRecord:owned] : nil;
    [recorder check:manage != nil _:@"tapping a managed package builds its action sheet"];
    BOOL hasRemove = NO, hasDisable = NO, hasPin = NO, hasCancel = NO;
    for (UIAlertAction *action in manage.actions) {
        if (action.style == UIAlertActionStyleDestructive) hasRemove = YES;
        if ([action.title isEqual:WKLocalized(@"addons.disable")]) hasDisable = YES;
        if ([action.title isEqual:WKLocalized(@"addons.pin")]) hasPin = YES;
        if (action.style == UIAlertActionStyleCancel) hasCancel = YES;
    }
    [recorder check:hasRemove _:@"and the sheet offers Remove, as its destructive action"];
    [recorder check:hasDisable && hasPin && hasCancel _:@"with Disable, Pin and Cancel beside it"];

    // No toolbar title is clipped. They are localized sentences ("Filters: Forever (1.60.1)",
    // and longer in German), and a fixed width cut one off on the iPad on 2026-11-05.
    BOOL clipped = NO;
    for (NSString *identifier in @[@"wow.addons.sort", @"wow.addons.filters", @"wow.addons.columns"]) {
        UIButton *button = (id)AKSelfTestFind(page.tableView.tableHeaderView, identifier);
        if (!button || button.hidden) continue;
        CGFloat needed = [button.titleLabel intrinsicContentSize].width;
        if (needed > CGRectGetWidth(button.bounds) + 0.5) clipped = YES;
    }
    [recorder check:!clipped _:@"no toolbar title is clipped"];

    // Nothing is drawn outside the list.
    CGFloat width = page.tableView.bounds.size.width;
    BOOL overflow = NO;
    for (UIView *cell in page.tableView.visibleCells) {
        CGRect frame = [cell convertRect:cell.bounds toView:page.tableView];
        if (CGRectGetMaxX(frame) > width + 0.5 || CGRectGetMinX(frame) < -0.5) overflow = YES;
    }
    [recorder check:!overflow _:@"no row is drawn outside the list"];

    // The popup bound, which every sheet in the app goes through.
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1000, 800)];
    UIViewController *oversized = [UIViewController new];
    oversized.view.frame = CGRectMake(0, 0, 1000, 800);
    [container addSubview:oversized.view];
    CGRect bounded = WKConstrainPopupToScreen(oversized, container);
    [recorder check:WKPopupMaximumScreenFraction == 0.85 &&
                   CGRectGetWidth(bounded) <= 850.5 && CGRectGetHeight(bounded) <= 680.5
                    _:@"a popup is bounded to 85 % of the presenting view"];

    // The Launcher Manager's two recommendation pages, on the installed build. The bundled
    // package is the one in this app's own bundle, located and verified by the shipped code;
    // merely building the page installs nothing.
    TKWoWAddonManagerViewController *bundledPage =
        [[TKWoWAddonManagerViewController alloc] initWithAddOnsDirectory:addons edition:@"Forever"
                                                          recommendation:TKAddonRecommendationWolkaraRoue];
    UIView *bundledView = bundledPage.view;
    bundledView.frame = CGRectMake(0, 0, 834, 1100);
    [bundledView layoutIfNeeded];
    [bundledPage.tableView layoutIfNeeded];
    [recorder check:bundledPage.recommendation == TKAddonRecommendationWolkaraRoue
                    _:@"the Duo recommendation opens the bundled-package page"];
    NSDictionary *bundle = bundledPage.bundledPackage;
    [recorder check:bundle != nil _:@"the app's own bundle carries a verified WolkaraRoue package"];
    NSString *release = [bundle[@"release"] isKindOfClass:NSString.class] ? bundle[@"release"] : nil;
    NSString *hash = [bundle[@"sha256"] isKindOfClass:NSString.class] ? bundle[@"sha256"] : nil;
    [recorder check:release.length > 0 && hash.length == 64
                    _:@"and the page knows its release and its SHA-256"];
    UILabel *bundledDetail = (id)AKSelfTestFind(bundledView, @"wow.addons.bundled.detail");
    [recorder check:bundledDetail != nil && release.length > 0 &&
                   [bundledDetail.text containsString:release]
                    _:@"the row shows that release"];
    UIButton *bundledInstall = (id)AKSelfTestFind(bundledView, @"wow.addons.bundled.install");
    [recorder check:bundledInstall != nil && !bundledInstall.hidden
                    _:@"with its own explicit Install action"];
    // Opening the page installed nothing: the temporary AddOns folder has only the fixtures.
    [recorder check:![[NSFileManager.defaultManager contentsOfDirectoryAtPath:addons error:NULL]
                        containsObject:@"WolkaraRoue"]
                    _:@"and opening the page installed nothing"];

    TKWoWAddonManagerViewController *macEverPage =
        [[TKWoWAddonManagerViewController alloc] initWithAddOnsDirectory:addons edition:@"Forever"
                                                          recommendation:TKAddonRecommendationMacEver];
    (void)macEverPage.view;
    [recorder check:macEverPage.recommendation == TKAddonRecommendationMacEver
                    _:@"the iPadOS recommendation opens the Mac-Ever page"];
    [recorder check:[macEverPage.recommendedProjectID isEqual:@1733200]
                    _:@"filtered to CurseForge project 1733200"];

    // The search field, and the sentence that comes before a destructive action. Both are
    // controls a person meets before anything is deleted, so both are checked on the build that
    // is installed rather than only in a fixture.
    [recorder check:AKSelfTestFind(view, @"wow.addons.search") != nil
                    _:@"the search field has a name a fixture and an audit can find"];
    NSString *ownedExplanation = WKLocalized(@"addons.manage.owned");
    [recorder check:ownedExplanation.length > 0 && ![ownedExplanation hasPrefix:@"addons."] &&
                   manage != nil && [manage.message containsString:ownedExplanation]
                    _:@"the action sheet says what Disable and Remove do to the package"];

    // The Add-On Manager's event log: off in the shipped default, one pair when it is on, and no
    // prohibited value in either line.
    BOOL logWasEnabled = TKAddonHubDiagnosticsEnabled();
    NSMutableArray<NSString *> *logLines = [NSMutableArray array];
    TKAddonHubSetSink(^(NSString *line) { [logLines addObject:line]; });
    TKAddonHubSetDiagnosticsEnabled(NO);
    TKAddonHubLogFlush();
    [logLines removeAllObjects];
    [recorder check:!TKAddonHubDiagnosticsEnabled()
                    _:@"the Add-On Manager's event log is off by default"];
    [recorder check:TKAddonHubActionBegin(TKAddonHubActionUpdate, nil) == nil
                    _:@"and the disabled path allocates no token"];
    TKAddonHubSetDiagnosticsEnabled(YES);
    TKAddonHubLogFlush();
    [logLines removeAllObjects];
    TKAddonHubActionToken *logToken = TKAddonHubActionBegin(TKAddonHubActionManage, @{
        TKAddonHubKeyIdentifier: @"selftest", TKAddonHubKeyProvider: TKAddonProvenanceUnmanaged,
        @"url": @"https://example.com/x.zip?token=secret" });
    TKAddonHubActionFinish(logToken, TKAddonHubOutcomeFailed, TKAddonHubFailureStore, nil);
    TKAddonHubLogFlush();
    BOOL logRedacted = logLines.count == 2;
    for (NSString *line in logLines)
        if ([line rangeOfString:@"http"].location != NSNotFound ||
            [line rangeOfString:@"secret"].location != NSNotFound) logRedacted = NO;
    [recorder check:logRedacted
                    _:@"and when it is on, one pair carries the action and outcome with no URL"];
    TKAddonHubSetDiagnosticsEnabled(logWasEnabled);
    TKAddonHubLogFlush();
    TKAddonHubSetSink(nil);

    // The diagnostics page the home gear's Settings sheet opens, built on the installed build.
    TKAddonDiagnosticsViewController *diagnosticsPage =
        [[TKAddonDiagnosticsViewController alloc] initWithInputDiagnosticsOn:NO];
    UIView *diagnosticsView = diagnosticsPage.view;
    diagnosticsView.frame = CGRectMake(0, 0, 834, 1100);
    [diagnosticsView layoutIfNeeded];
    UITableViewCell *eventsCell = [diagnosticsPage tableView:diagnosticsPage.tableView
                                  cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    UITableViewCell *inputCell = [diagnosticsPage tableView:diagnosticsPage.tableView
                                 cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
    UISwitch *eventsSwitch = (UISwitch *)eventsCell.accessoryView;
    UISwitch *inputSwitch = (UISwitch *)inputCell.accessoryView;
    [recorder check:[eventsSwitch.accessibilityIdentifier isEqual:@"wow.addons.diagnostics.events"] &&
                   [inputSwitch.accessibilityIdentifier isEqual:@"wow.addons.diagnostics.input"]
                    _:@"the diagnostics page carries both switches, each with its own name"];
    [recorder check:!eventsSwitch.isOn || TKAddonHubDiagnosticsEnabled()
                    _:@"and the event switch draws the stored value"];

    // The other three sheets, as they are offered. A `UIAlertAction` handler cannot be
    // invoked here, so what is asserted is the sheet a person meets before anything happens;
    // the store calls its buttons make are covered by the package tests on the Mac.
    UIAlertController *linkSheet = [page linkSheetForRecord:fixture];
    BOOL hasLinkSearch = NO, hasLinkCancel = NO;
    for (UIAlertAction *action in linkSheet.actions) {
        if ([action.title isEqual:WKLocalized(@"addons.link.search")]) hasLinkSearch = YES;
        if (action.style == UIAlertActionStyleCancel) hasLinkCancel = YES;
    }
    [recorder check:linkSheet != nil && [linkSheet.message isEqual:WKLocalized(@"addons.link.message")] &&
                   hasLinkSearch && hasLinkCancel
                    _:@"a package with no project gets a link sheet with its search and a cancel"];
    UIAlertController *removal = [page removalConfirmationForRecord:fixture];
    NSUInteger removalDestructive = 0;
    for (UIAlertAction *action in removal.actions)
        if (action.style == UIAlertActionStyleDestructive) removalDestructive += 1;
    [recorder check:[removal.title containsString:fixture.name] && removalDestructive == 1 &&
                   [removal.message isEqual:WKLocalized(@"addons.remove.messageFound")]
                    _:@"removing a folder this app found asks first, names it, and offers one Remove"];
    NSError *groupError = nil;
    TKAddonGroup *group = [store createGroupNamed:@"Self-test group" error:&groupError];
    if (!group)
        WKLog("selftest", @"addons-page: group creation failed (%@); groups now %lu",
              groupError.localizedDescription ?: @"no reason", (unsigned long)store.groups.count);
    [recorder check:group != nil _:@"a group can be created for the membership sheet"];
    UIAlertController *groupSheet = group ? [page groupSheetForRecord:fixture] : nil;
    BOOL listsGroup = NO;
    for (UIAlertAction *action in groupSheet.actions)
        if ([action.title isEqual:@"Self-test group"]) listsGroup = YES;
    [recorder check:groupSheet != nil && listsGroup
                    _:@"and the group sheet lists it with a cancel"];
    [recorder check:[store setGroup:store.groups.firstObject member:fixture joined:YES error:&groupError]
                    _:@"a package joins that group"];
    [recorder check:store.groups.firstObject.members.count == 1 _:@"and the membership is stored"];
    [recorder check:[store setGroup:store.groups.firstObject member:fixture joined:NO error:&groupError]
                    _:@"and leaves it again"];
    [recorder check:[store removeGroup:store.groups.firstObject error:&groupError]_:@"the group is removed"];

    // Browse's own first row, drawn from the page's sections. The tab is set directly rather than
    // through the segmented control: switching to Discover would spend a player's saved provider
    // key on three queries the check does not need, and the simulator fixture already drives the
    // control itself. With a key saved the row is Sort; without one it is the single explicit
    // first-run action.
    [page setValue:@(TKAddonHubTabBrowse) forKey:@"_tab"];
    BOOL hasKey = [[page valueForKey:@"hasKey"] boolValue];
    UITableViewCell *accessRow = [page tableView:page.tableView
                           cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    NSString *accessIdentifier = accessRow.accessibilityIdentifier;
    [recorder check:page.tab == TKAddonHubTabBrowse &&
                   [accessIdentifier isEqual:(hasKey?@"wow.addons.browse.sort":@"wow.addons.setupAccess")]
                    _:@"and Browse's first row is named for its state (setup access, or sort with a key)"];
    [page setValue:@(TKAddonHubTabMyAddOns) forKey:@"_tab"];
    [recorder check:page.tab == TKAddonHubTabMyAddOns _:@"and back to My Add-ons"];
    NSUInteger allRecords = page.visibleRecords.count;
    [page searchBar:nil textDidChange:@"SelftestFixture"];
    [recorder check:page.visibleRecords.count == 1 _:@"search narrows the list"];
    [page searchBar:nil textDidChange:@""];
    [recorder check:page.visibleRecords.count == allRecords _:@"and clearing it restores the list"];
    [page setValue:@[ @{ @"id": @1, @"name": @"Fixture" } ] forKey:@"_results"];
    [page setValue:@(2) forKey:@"_totalCount"];
    [page setValue:@(TKAddonHubTabBrowse) forKey:@"_tab"];
    UITableViewCell *moreRow = [page tableView:page.tableView
                            cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]];
    [recorder check:[moreRow.accessibilityIdentifier isEqual:@"wow.addons.loadMore"]
                    _:@"Load more is a named row of the page"];
    [page setValue:@[] forKey:@"_results"]; [page setValue:@(0) forKey:@"_totalCount"];
    [page setValue:@(TKAddonHubTabMyAddOns) forKey:@"_tab"];
    NSString *jobKey = [NSString stringWithFormat:@"project:%@", fixture.provider[TKAddonProviderProjectID]];
    [TKAddonInstallQueue.shared addKey:jobKey name:@"Fixture" size:0 details:nil
        prepare:^(TKAddonJobRequest found) { (void)found; } install:^BOOL(NSURL *archive, NSError **error) { (void)archive; (void)error; return NO; } completion:nil];
    [recorder check:[page updateResultForRecord:fixture] == TKAddonUpdateResultDownloading
                    _:@"a package whose archive is in flight reads as downloading"];
    [page startRowActionForRecord:fixture];
    [recorder check:![TKAddonInstallQueue.shared jobForKey:jobKey]
                    _:@"and cancelling it clears that state instead of leaving it stuck"];

    // --- the provider tabs draw a named state, and a result draws as its own project row
    [page setValue:@(TKAddonHubTabDiscover) forKey:@"_tab"];
    UITableViewCell *discoverRow = [page tableView:page.tableView
                               cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    NSString *discoverIdentifier = discoverRow.accessibilityIdentifier;
    [recorder check:[discoverIdentifier isEqual:(hasKey?@"wow.addons.discover.state":@"wow.addons.setupAccess")]
                    _:@"Discover draws one named state row: its own state, or the first-run action"];
    [page setValue:@(TKAddonHubTabBrowse) forKey:@"_tab"];
    [page setValue:@[ @{ @"id": @424242, @"name": @"Self-test project", @"allowModDistribution": @YES,
                         @"downloadCount": @1 } ] forKey:@"_results"];
    [page setValue:@(1) forKey:@"_totalCount"];
    UITableViewCell *projectRow = [page tableView:page.tableView
                                cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
    [recorder check:[projectRow.accessibilityIdentifier isEqual:@"wow.addons.project.424242"]
                    _:@"a provider result is drawn as its own named project row"];
    [recorder check:AKSelfTestFind(projectRow, @"wow.addons.project.424242.install") != nil
                    _:@"with its own Install control"];
    [page setValue:@[] forKey:@"_results"];
    [page setValue:@(0) forKey:@"_totalCount"];
    [page setValue:@(TKAddonHubTabMyAddOns) forKey:@"_tab"];

    // --- the menus the toolbar opens, built from the same table as the buttons
    UIMenu *sortMenuBuilt = [page sortMenu];
    UIMenu *filterMenuBuilt = [page filterMenu];
    UIMenu *columnsMenuBuilt = [page columnsMenu];
    UIMenu *installedSortBuilt = [page installedSortMenu];
    UIMenu *installedFilterBuilt = [page installedFilterMenu];
    UIMenu *keyMenuBuilt = [page keyMenu];
    UIMenu *sortFields = sortMenuBuilt.children.firstObject;
    UIMenu *sortDirection = sortMenuBuilt.children.count > 1 ? sortMenuBuilt.children[1] : nil;
    [recorder check:sortMenuBuilt.children.count == 2 &&
                   [sortFields isKindOfClass:UIMenu.class] && sortFields.children.count >= 3 &&
                   [sortDirection isKindOfClass:UIMenu.class] && sortDirection.children.count == 2
                    _:@"Sort builds a field list and an ascending/descending pair"];
    [recorder check:filterMenuBuilt.children.count == 3 && installedSortBuilt.children.count == 3 &&
                   installedFilterBuilt.children.count == 5 && columnsMenuBuilt.children.count >= 3 &&
                   keyMenuBuilt.children.count == 2
                    _:@"Filter, Columns, My Add-ons and the key menu each build their own entries"];
    NSMutableArray<UIMenu *> *menusToCheck = [NSMutableArray arrayWithObjects:
        sortMenuBuilt, filterMenuBuilt, columnsMenuBuilt, installedSortBuilt, installedFilterBuilt,
        keyMenuBuilt, nil];
    for (UIMenu *menu in [menusToCheck copy])
        for (UIMenuElement *element in menu.children)
            if ([element isKindOfClass:UIMenu.class]) [menusToCheck addObject:(UIMenu *)element];
    BOOL menuTitlesAreSentences = YES;
    for (UIMenu *menu in menusToCheck)
        for (UIMenuElement *element in menu.children)
            if (![element isKindOfClass:UIMenu.class] &&
                (element.title.length == 0 || [element.title hasPrefix:@"addons."]))
                menuTitlesAreSentences = NO;
    [recorder check:menuTitlesAreSentences
                    _:@"and every entry, submenu included, reads as a sentence"];

    // The Files import explains itself before the picker opens, and a multi-package update names
    // the packages it will replace.
    UIAlertController *importSheet = [page importExplanationSheet];
    [recorder check:importSheet != nil && [importSheet.message containsString:@"ZIP"] &&
                   [[importSheet.actions valueForKey:@"title"] containsObject:WKLocalized(@"addons.import.explain.choose")] &&
                   [[importSheet.actions valueForKey:@"title"] containsObject:WKLocalized(@"common.cancel")]
                    _:@"the Files import explains what it accepts before the picker opens"];
    UIAlertController *bulkSheet = [page bulkConfirmationForRecords:@[owned]
                                                              title:WKLocalized(@"addons.update.allTitle")
                                                               verb:WKLocalized(@"addons.updateAll")];
    [recorder check:[bulkSheet.message containsString:(owned.name ?: owned.identifier)]
                    _:@"a multi-package update names the packages it will replace"];
    // A failed install says why, and can be tried again or taken off the list.
    TKAddonInstallJob *failedJob = [TKAddonInstallJob new];
    [failedJob setValue:@"Fixture" forKey:@"name"];
    [failedJob setValue:@(TKAddonJobFailed) forKey:@"state"];
    [failedJob setValue:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet
        userInfo:@{NSLocalizedDescriptionKey:@"offline"}] forKey:@"error"];
    UIAlertController *failedSheet = [page failedJobSheet:failedJob];
    [recorder check:[failedSheet.title isEqual:@"Fixture"] && [failedSheet.message isEqual:@"offline"] &&
                   failedSheet.actions.count == 3
                    _:@"a failed install shows its reason, Retry and a way off the list"];

    // --- selection, and the bulk control's own state. Nothing here touches a file.
    [page selectAll];
    NSSet<NSString *> *selectedAll = [page valueForKey:@"_selected"];
    [recorder check:selectedAll.count == 1 && [selectedAll containsObject:owned.identifier]
                    _:@"Select All takes the one package this app owns, not the folder it found"];
    [page clearSelection];
    [recorder check:[[page valueForKey:@"_selected"] count] == 0 _:@"and Clear empties the selection"];
    [page setSelectedIdentifier:fixture.identifier selected:YES];
    [recorder check:[[page valueForKey:@"_selected"] count] == 1
                    _:@"a row's own checkbox adds exactly that package"];
    [page clearSelection];
    [page updateToolbar];
    [recorder check:[[page valueForKey:@"_updateAllButton"] isEnabled] == NO
                    _:@"and with nothing eligible Update All is offered disabled, not dead"];

    [files removeItemAtPath:root error:NULL];
}

// The provider reads, with the key this app already holds. A provider answer arrives on the main
// queue, so this is a retry state machine rather than a nested run loop: a block already running
// on the main queue cannot drain the queue it is on. Nothing is written - no install, no update,
// no manifest change - and the key is used for the request and nothing else.
static TKWoWAddonManagerViewController *AKSelfTestProviderPage;
static NSString *AKSelfTestProviderRoot;
static NSInteger AKSelfTestProviderStep;
static BOOL AKSelfTestProviderInstallStarted;

static void AKSelfTestRunProviderStep(AKSelfTestRecorder *recorder, NSInteger attempts) {
    TKWoWAddonManagerViewController *page=AKSelfTestProviderPage;
    if (AKSelfTestProviderStep == 0) {
        NSFileManager *files=NSFileManager.defaultManager;
        AKSelfTestProviderRoot=[NSTemporaryDirectory() stringByAppendingPathComponent:@"selftest-provider"];
        [files removeItemAtPath:AKSelfTestProviderRoot error:NULL];
        NSString *addons=[AKSelfTestProviderRoot stringByAppendingPathComponent:@"Interface/AddOns"];
        [files createDirectoryAtPath:addons withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *key=[[TKAddonCredentialStore new] curseForgeKey:NULL];
        [recorder check:key.length > 0 _:@"a CurseForge key is saved in this app's Keychain"];
        if (!key.length) {
            [files removeItemAtPath:AKSelfTestProviderRoot error:NULL];
            AKSelfTestLogVerdict(recorder, AKSelfTestProvider);
            return;
        }
        page=[[TKWoWAddonManagerViewController alloc] initWithAddOnsDirectory:addons edition:@"Forever"];
        (void)page.view;
        AKSelfTestProviderPage=page;
        [page setValue:@(TKAddonHubTabDiscover) forKey:@"_tab"];
        [page fetchDiscover];
        AKSelfTestProviderStep=1;
        attempts=75;
    }
    if (AKSelfTestProviderStep == 1) {
        if ([[page valueForKey:@"_discoverLoading"] boolValue] && attempts > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ AKSelfTestRunProviderStep(recorder, attempts - 1); });
            return;
        }
        NSArray *sections=[page valueForKey:@"_discoverSections"];
        NSString *status=[page valueForKey:@"_discoverStatus"];
        [recorder check:sections.count > 0
                        _:[NSString stringWithFormat:@"Discover answers with sections (status: %@)",
                            status.length ? status : @"none"]];
        [page setValue:@(TKAddonHubTabBrowse) forKey:@"_tab"];
        [page beginBrowse];
        AKSelfTestProviderStep=2;
        attempts=75;
    }
    if (AKSelfTestProviderStep == 2) {
        NSString *status=[page valueForKey:@"_browseStatus"];
        NSArray *results=[page valueForKey:@"_results"];
        if ([status isEqual:WKLocalized(@"addons.loading")] && attempts > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ AKSelfTestRunProviderStep(recorder, attempts - 1); });
            return;
        }
        NSNumber *total=[page valueForKey:@"_totalCount"];
        [recorder check:results.count > 0 && total.integerValue >= (NSInteger)results.count
                        _:[NSString stringWithFormat:@"Browse answers with a first page and its total (status: %@)",
                            status.length ? status : @"none"]];
        if (results.count) {
            NSDictionary *first=results.firstObject;
            NSNumber *modID=[first[@"id"] isKindOfClass:NSNumber.class]?first[@"id"]:nil;
            UITableViewCell *row=[page tableView:page.tableView
                            cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
            NSString *expected=modID?[NSString stringWithFormat:@"wow.addons.project.%@",modID]
                                    :@"wow.addons.project";
            [recorder check:[row.accessibilityIdentifier isEqual:expected] &&
                           AKSelfTestFind(row, [expected stringByAppendingString:@".install"]) != nil
                            _:@"and the first provider result draws as its own project row with Install"];
        }
        AKSelfTestProviderStep=3;
    }
    if (AKSelfTestProviderStep == 3) {
        // Install the first live result into the temporary store: a real download and a real
        // import, into a directory this test owns. The user's game is not involved, and the
        // record is removed again before the run ends.
        TKAddonStore *store=[page valueForKey:@"_store"];
        if (!AKSelfTestProviderInstallStarted && store.records.count == 0) {
            AKSelfTestProviderInstallStarted=YES;
            // The first result may be a project whose author does not allow downloads through the
            // API; the row shows Open for it, not Install. Take the first one the page would
            // actually install.
            NSArray *results=[page valueForKey:@"_results"];
            NSDictionary *target=nil;
            for (NSDictionary *entry in results) {
                id allow=entry[@"allowModDistribution"];
                if (![allow isKindOfClass:NSNumber.class] || [allow boolValue]) { target=entry; break; }
            }
            if (target) [page installMod:target];
            attempts=75;
        }
        if (store.records.count == 0 && attempts > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ AKSelfTestRunProviderStep(recorder, attempts - 1); });
            return;
        }
        TKAddonRecord *installed=store.records.firstObject;
        [recorder check:installed != nil && installed.managed && installed.provider != nil
                        _:@"installing the first live result records a managed package with its provider identity"];
        if (installed) [store removeRecord:installed error:NULL];
        [recorder check:store.records.count == 0 _:@"and removing it leaves the temporary store empty"];
        AKSelfTestProviderStep=4;
        attempts=0;
    }
    if (AKSelfTestProviderStep == 4) {
        // The key's own lifecycle, with the value this app already holds. A write is proved to work
        // before anything is removed, so a failure cannot leave the Keychain empty.
        TKAddonCredentialStore *credentials=[TKAddonCredentialStore new];
        NSString *key=[credentials curseForgeKey:NULL];
        NSError *keyError=nil;
        BOOL rewrote=key.length > 0 && [credentials storeCurseForgeKey:key error:&keyError];
        [recorder check:rewrote _:@"the key can be written back to the Keychain unchanged"];
        if (rewrote) {
            BOOL removed=[credentials removeCurseForgeKey:&keyError];
            [recorder check:removed && [credentials curseForgeKey:NULL].length == 0
                            _:@"and removing it leaves no key behind"];
            BOOL restored=[credentials storeCurseForgeKey:key error:&keyError];
            if (!restored)
                WKLog("selftest", @"addons-provider: the key could not be restored (%@)",
                      keyError.localizedDescription ?: @"no reason");
            [recorder check:restored && [[credentials curseForgeKey:NULL] isEqual:key]
                            _:@"and it is put back exactly as it was found"];
        }
        AKSelfTestProviderStep=5;
    }
    TKAddonStore *store=[page valueForKey:@"_store"];
    NSString *support=[store valueForKey:@"support"];
    if ([support isKindOfClass:NSString.class] && support.length)
        [NSFileManager.defaultManager removeItemAtPath:support error:NULL];
    [NSFileManager.defaultManager removeItemAtPath:AKSelfTestProviderRoot error:NULL];
    AKSelfTestProviderPage=nil;
    AKSelfTestProviderRoot=nil;
    AKSelfTestProviderStep=0;
    AKSelfTestProviderInstallStarted=NO;
    AKSelfTestLogVerdict(recorder, AKSelfTestProvider);
}

// The app's own language, on the device, in both directions.
//
// The localization table check runs on the Mac; this is the other half - that the strings the
// app actually reads on the iPad are the German ones, that the home page redraws into them
// without a relaunch, and that the choice the user had is exactly what it was afterwards.
@interface TKWoWViewController (AKSelfTestLanguage)
- (void)render;
@end

static void AKSelfTestRunLanguage(AKSelfTestRecorder *recorder, NSInteger attempts) {
    WKLocalization *localization = WKLocalization.shared;
    TKWoWViewController *page = AKSelfTestHomePage();
    // The page is built during launch. What this checks is what the page *says*, not whether it
    // has been composited, so the view merely has to exist - a window is not required and
    // waiting for one only made the result depend on launch ordering.
    BOOL ready = page != nil;
    if (!ready && attempts == 175) {
        // One line, once, so a failure says whether the page was missing or never drew.
        WKLog("selftest", @"language: waiting for the home page (scenes=%lu)",
              (unsigned long)UIApplication.sharedApplication.connectedScenes.count);
    }
    if (!ready && attempts > 0) {
        // No check is recorded while waiting, so a retry cannot count anything twice.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            AKSelfTestRunLanguage(recorder, attempts - 1);
        });
        return;
    }
    [recorder check:ready _:@"the home page exists, so its words can be read"];
    if (!ready) { AKSelfTestLogVerdict(recorder, AKSelfTestLanguage); return; }
    [page loadViewIfNeeded];

    WKAppLanguage before = localization.language;

    localization.language = WKAppLanguageGerman;
    [recorder check:localization.resolvedLanguage == WKAppLanguageGerman
                    _:@"German is the language in use"];
    // The strings this change added or renamed, read the way the app reads them.
    [recorder check:[WKLocalized(@"home.box.edition") isEqual:@"Spielverwaltung"]
                    _:@"the Game Settings Manager heading is German"];
    [recorder check:[WKLocalized(@"home.box.voice") isEqual:@"Eingabeverwaltung"]
                    _:@"the Input Manager heading is German"];
    [recorder check:[WKLocalized(@"addons.action.install") isEqual:@"Installieren"]
                    _:@"the row's Install action is German"];
    [recorder check:[WKLocalized(@"addons.select.all") isEqual:@"Alle auswählen"]
                    _:@"the Select All action is German"];
    [recorder check:[WKLocalizedFormat(@"home.edition.row", @"Forever") isEqual:@"Spieledition: Forever"]
                    _:@"the edition row reads as a German sentence with the edition in it"];
    [recorder check:[WKLocalizedFormat(@"addons.filters.forever", @"1.60.1") isEqual:@"Forever (Fassung 1.60.1)"]
                    _:@"the Forever filter names its version in German"];
    // The change posts its notification, and the page that is already up rewrites its own
    // words through -localize. Asking the label is the check; asking the table again would
    // only prove the table.
    UILabel *heading = (UILabel *)AKSelfTestFind(page.view, @"wow.heading.edition");
    [recorder check:heading != nil && [heading.text isEqual:@"SPIELVERWALTUNG"]
                    _:@"the live home page shows the German heading"];
    UIButton *edition = (UIButton *)AKSelfTestFind(page.view, @"wow.edition");
    [recorder check:edition != nil &&
                   [[edition configuration].title hasPrefix:@"Spieledition: "]
                    _:@"and the live edition row reads in German"];

    localization.language = WKAppLanguageEnglish;
    [recorder check:localization.resolvedLanguage == WKAppLanguageEnglish
                    _:@"English comes back"];
    heading = (UILabel *)AKSelfTestFind(page.view, @"wow.heading.edition");
    [recorder check:heading != nil && [heading.text isEqual:@"GAME SETTINGS MANAGER"]
                    _:@"and the live page reads English again"];

    // Put the user's own choice back, whatever it was.
    localization.language = before;
    heading = (UILabel *)AKSelfTestFind(page.view, @"wow.heading.edition");
    [recorder check:localization.language == before
                    _:@"the language the user had is restored"];
    (void)heading;
    AKSelfTestLogVerdict(recorder, AKSelfTestLanguage);
}

// The pointer-latency counters, made readable.
//
// The plan's gate is three five-minute sweeps and a p95/p99 per sweep, and that gate needs the
// numbers written down, not inferred from a log of events. The counters are aggregation-only by
// design, so this is the one call that prints them: one line per counter, in milliseconds, with
// the sample count beside it so a sweep with nothing in it cannot pass for a fast one.
static NSString *AKSelfTestLatencyLine(NSString *name, AKTimingSamples *samples) {
    return [NSString stringWithFormat:@"latency: %@ n=%lu p50=%.2fms p95=%.2fms p99=%.2fms max=%.2fms",
            name, (unsigned long)samples.count, [samples percentile:0.50],
            [samples percentile:0.95], [samples percentile:0.99], samples.maximum];
}

static void AKSelfTestRunLatency(AKSelfTestRecorder *recorder) {
    AKControllerInspector *inspector = AKControllerInspector.shared;
    AKInputRouter *router = AKInputRouter.shared;
    AKTimingSamples *callback = inspector.callbackTiming;
    AKTimingSamples *handoff = inspector.handoffTiming;
    AKTimingSamples *pointer = router.pointerTiming;

    [recorder check:callback != nil && handoff != nil && pointer != nil
                    _:@"the three latency counters exist"];

    // A percentile that is out of order would mean the ring is being read wrong, which is the
    // one arithmetic mistake that would silently flatter every sweep.
    BOOL ordered = YES;
    for (AKTimingSamples *samples in @[callback, handoff, pointer]) {
        if (!samples.count) continue;
        double p50 = [samples percentile:0.50], p95 = [samples percentile:0.95];
        double p99 = [samples percentile:0.99], maximum = samples.maximum;
        if (!(p50 <= p95 && p95 <= p99 && p99 <= maximum)) ordered = NO;
    }
    [recorder check:ordered _:@"p50 <= p95 <= p99 <= max on every counter"];

    // These lines are the sweep's result. They are written whatever the checks above say, so a
    // sweep is never reported without its numbers.
    WKLog("selftest", @"%@", AKSelfTestLatencyLine(@"controller.callback", callback));
    WKLog("selftest", @"%@", AKSelfTestLatencyLine(@"controller.handoff", handoff));
    WKLog("selftest", @"%@", AKSelfTestLatencyLine(@"pointer.dispatchToNextFrame", pointer));
    [recorder check:YES _:@"the counters are printed for the sweep record"];

    // Clear them, so one sweep never carries another's samples.
    [inspector resetDiagnostics];
    [pointer reset];
}

#if TARGET_OS_SIMULATOR
@protocol AKPresentationHost <NSObject>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, strong) TKLaunchProgressView *launchProgress;
@property(nonatomic, strong) UIButton *diagnosticsButton;
@property(nonatomic, strong) TKWoWViewController *wowController;
@property(nonatomic, strong) UINavigationController *navigation;
- (void)showStatusScreen;
- (void)showStartStopped;
- (void)showClosingPage:(NSString *)reason;
@end

// Keep the shipping presentation and lifecycle methods; refuse the network boundary.
// A surprising first-appearance update is a test failure, never a live request.
static NSUInteger AKPresentationUpdateRequests;
@interface AKPresentationWoWController : TKWoWViewController
@end
@implementation AKPresentationWoWController
- (void)checkForUpdatesAndLaunch:(BOOL)launch { (void)launch; AKPresentationUpdateRequests++; }
- (void)checkForUpdatesAndLaunch:(BOOL)launch install:(BOOL)install {
    (void)launch; (void)install; AKPresentationUpdateRequests++;
}
@end

static BOOL AKPresentationVisible(UIView *view, UIWindow *window) {
    if (!view || view.window != window || view.hidden || view.alpha <= 0) return NO;
    for (UIView *parent = view.superview; parent; parent = parent.superview)
        if (parent.hidden || parent.alpha <= 0) return NO;
    CGRect frame = [view convertRect:view.bounds toView:window];
    return frame.size.width > 0 && frame.size.height > 0 && CGRectContainsRect(window.bounds, frame);
}

static BOOL AKPresentationLabelsFit(UIView *view, UIWindow *window) {
    if (view.hidden || view.alpha <= 0) return YES;
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        if (label.text.length) {
            CGSize needed = [label sizeThatFits:CGSizeMake(label.bounds.size.width, CGFLOAT_MAX)];
            if (!AKPresentationVisible(label, window) || needed.height > ceil(label.bounds.size.height) + 1 ||
                needed.width > ceil(label.bounds.size.width) + 1) {
                WKLog("selftest", @"presentation clipped label bounds=%@ needed=%@ frame=%@",
                    NSStringFromCGRect(label.bounds), NSStringFromCGSize(needed),
                    NSStringFromCGRect([label convertRect:label.bounds toView:window]));
                return NO;
            }
        }
    }
    for (UIView *child in view.subviews)
        if (!AKPresentationLabelsFit(child, window)) return NO;
    return YES;
}

// Separate main-queue turns prove that the UI remains responsive. Never pump a nested
// run loop from a main-queue block: it cannot deliver another main-queue callback.
static void AKSelfTestPresentation(AKSelfTestRecorder *recorder, NSUInteger step) {
    static WKAppLanguage originalLanguage;
    static NSString *fixtureDirectory;
    id<AKPresentationHost> host = nil;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if ([candidate isKindOfClass:UIWindowScene.class] &&
            [candidate.delegate respondsToSelector:@selector(showClosingPage:)]) {
            scene = (UIWindowScene *)candidate;
            host = (id<AKPresentationHost>)candidate.delegate;
            break;
        }
    }
    if (!host || !host.window.rootViewController) {
        [recorder check:NO _:@"the shipping scene delegate and root window exist"];
        AKSelfTestLogVerdict(recorder, AKSelfTestHostPresentation);
        _exit(1);
    }
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    BOOL closeButton = [arguments containsObject:@"--presentation-close"];
    BOOL largeGerman = [arguments containsObject:@"--presentation-german-large"];
    if (step == 0) {
        originalLanguage = WKLocalization.shared.language;
        WKLocalization.shared.language = largeGerman ? WKAppLanguageGerman : WKAppLanguageEnglish;
        if (largeGerman) host.window.rootViewController.traitOverrides.preferredContentSizeCategory =
            UIContentSizeCategoryAccessibilityExtraExtraExtraLarge;
        host.status.text = WKLocalized(@"home.status.starting.detail");
        [host.launchProgress start];
        [host.window layoutIfNeeded];
        [recorder check:host.window.keyWindow && !host.window.hidden _:@"startup uses a visible key window"];
        [recorder check:AKPresentationVisible(host.status, host.window) _:@"startup status is inside the real window"];
        [recorder check:AKPresentationVisible(host.launchProgress, host.window) _:@"running progress is inside the real window"];
    } else if (step == 1) {
        [recorder check:!host.launchProgress.hidden _:@"startup survives another responsive main-queue turn"];
        [host showStartStopped];
        [host.window layoutIfNeeded];
        [recorder check:host.launchProgress.hidden _:@"failed startup stops and hides elapsed progress"];
        [recorder check:AKPresentationVisible(host.diagnosticsButton, host.window)
            _:@"failed startup exposes diagnostics in the real window"];
        // Use an empty temporary library, never the user's application store. Enter startup
        // before attaching the page, so its first appearance cannot start an update request.
        fixtureDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        TKAppLibrary *library = [[TKAppLibrary alloc] initWithDocuments:[fixtureDirectory stringByAppendingPathComponent:@"Documents"]
            storage:[fixtureDirectory stringByAppendingPathComponent:@"Storage"] profiles:@[]];
        host.wowController = [[AKPresentationWoWController alloc] initWithLibrary:library];
        host.navigation = [[UINavigationController alloc] initWithRootViewController:host.wowController];
        [host showStatusScreen];
        host.window.rootViewController = host.navigation;
        if (largeGerman) host.wowController.traitOverrides.preferredContentSizeCategory =
            UIContentSizeCategoryAccessibilityExtraExtraExtraLarge;
        [host.window layoutIfNeeded];
    } else if (step == 2) {
        WKLog("selftest", @"public startup geometry window=%@ status=%@ progress=%@",
            NSStringFromCGRect(host.window.bounds), NSStringFromCGRect([host.status convertRect:host.status.bounds toView:host.window]),
            NSStringFromCGRect([host.launchProgress convertRect:host.launchProgress.bounds toView:host.window]));
        [recorder check:host.status == host.wowController.startupStatusLabel &&
            host.launchProgress == host.wowController.launchProgress
            _:@"the Shell uses the public launcher's actual status and progress objects"];
        [recorder check:AKPresentationVisible(host.status, host.window) &&
            AKPresentationVisible(host.launchProgress, host.window)
            _:@"public startup status and progress are visible in the scene"];
        [host showStartStopped];
        [host.window layoutIfNeeded];
        WKLog("selftest", @"public failure geometry status=%@ diagnostics=%@",
            NSStringFromCGRect([host.status convertRect:host.status.bounds toView:host.window]),
            NSStringFromCGRect([host.diagnosticsButton convertRect:host.diagnosticsButton.bounds toView:host.window]));
        [recorder check:host.launchProgress.hidden && AKPresentationVisible(host.diagnosticsButton, host.window)
            _:@"public failed startup stops progress and exposes diagnostics"];
        [host showClosingPage:WKLocalized(@"shell.session.gameClosed")];
    } else {
        UIWindow *closing = nil;
        for (UIWindow *window in scene.windows)
            if (window.keyWindow && window.windowLevel > host.window.windowLevel) closing = window;
        if (largeGerman) closing.rootViewController.traitOverrides.preferredContentSizeCategory =
            UIContentSizeCategoryAccessibilityExtraExtraExtraLarge;
        [closing layoutIfNeeded];
        UIView *root = closing.rootViewController.view;
        UIButton *button = (id)AKSelfTestFind(root, @"wolkaraforever.closing.close");
        UILabel *countdown = (id)AKSelfTestFind(root, @"wolkaraforever.closing.countdown");
        UIImageView *mark = (id)AKSelfTestFind(root, @"wolkaraforever.closing.mark");
        WKLog("selftest", @"presentation geometry window=%@ Close=%@ mark=%@ image=%d countdown=%@",
            NSStringFromCGRect(closing.bounds), NSStringFromCGRect([button convertRect:button.bounds toView:closing]),
            NSStringFromCGRect([mark convertRect:mark.bounds toView:closing]), mark.image != nil,
            NSStringFromCGRect([countdown convertRect:countdown.bounds toView:closing]));
        [recorder check:closing != nil && !closing.hidden && closing.windowScene == scene
            _:@"closing replaces the key window in the actual scene"];
        [recorder check:AKPresentationVisible(button, closing) && button.bounds.size.height >= 44
            _:@"Close remains visible with a full touch target"];
        [recorder check:mark.image != nil && AKPresentationVisible(mark, closing)
            _:@"the closing page displays its actual bundled mark"];
        [recorder check:AKPresentationVisible(countdown, closing) && countdown.text.integerValue < 5 &&
            countdown.text.integerValue > 0 _:@"the visible countdown advances on the main run loop"];
        [recorder check:AKPresentationLabelsFit(root, closing) _:@"closing text fits without clipping in the actual window"];
        CGPoint point = [button convertPoint:CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds)) toView:closing];
        UIView *hit = [closing hitTest:point withEvent:nil];
        [recorder check:hit == button || [hit isDescendantOfView:button] _:@"Close receives the window's hit test"];
        [recorder check:AKPresentationUpdateRequests == 0 _:@"presentation never requested a provider update"];
        recorder.detail = largeGerman ? @"shipping UIKit scene, German largest text, Close exit" :
            @"shipping UIKit scene, English default text, countdown exit";
        WKLocalization.shared.language = originalLanguage;
        [NSFileManager.defaultManager removeItemAtPath:fixtureDirectory error:NULL];
        AKSelfTestLogVerdict(recorder, AKSelfTestHostPresentation);
        if (recorder.passed != recorder.total) _exit(1);
        [NSNotificationCenter.defaultCenter addObserverForName:WKHostWillEndProcessNotification object:nil
            queue:nil usingBlock:^(__unused NSNotification *note) {
                WKLog("selftest", @"HOST PRESENTATION EXIT: shipping cleanup observed");
            }];
        if (closeButton) [button sendActionsForControlEvents:UIControlEventTouchUpInside];
        return; // The shipping countdown or Close action owns process termination.
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((step < 2 ? 0.3 : 1.3) * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{ AKSelfTestPresentation(recorder, step + 1); });
}
#endif

void AKRunSelfTest(NSString *name) {
    AKSelfTestRecorder *recorder = [AKSelfTestRecorder new];
    recorder.detail = @"";
    WKLog("selftest", @"selftest: %@ starting", name);
#if TARGET_OS_SIMULATOR
    if ([name isEqualToString:AKSelfTestHostPresentation]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ AKSelfTestPresentation(recorder, 0); });
        return;
    }
#endif
    if ([name isEqualToString:AKSelfTestRenderProfile]) {
        // On the main queue: it presents, reads back what was presented and dismisses, all of
        // which is main-queue work, and none of it waits. The attempts cover the automatic
        // check that runs the moment the home page appears, during which the row declines.
        AKSelfTestRenderProfilePress(recorder, 150);
        return;
    }
    if ([name isEqualToString:AKSelfTestLatency]) {
        // On the main queue: the counters are read and reset where the input path writes them.
        AKSelfTestOnMain(^{ AKSelfTestRunLatency(recorder); });
        AKSelfTestLogVerdict(recorder, name);
        return;
    }
    if ([name isEqualToString:AKSelfTestLanguage]) {
        // On the main queue, and it logs its own verdict once the page is up.
        AKSelfTestRunLanguage(recorder, 175);
        return;
    }
    if ([name isEqualToString:AKSelfTestAddonsPage]) {
        // On the main queue: it builds and lays out UIKit views and changes none.
        AKSelfTestOnMain(^{ AKSelfTestRunAddonsPage(recorder); });
        AKSelfTestLogVerdict(recorder, name);
        return;
    }
    if ([name isEqualToString:AKSelfTestProvider]) {
        // Reads the provider with the key this app already has; writes nothing. The step machine
        // writes its own verdict when the answers are in.
        AKSelfTestProviderStep=0; AKSelfTestProviderPage=nil; AKSelfTestProviderRoot=nil;
        AKSelfTestOnMain(^{ AKSelfTestRunProviderStep(recorder, 0); });
        return;
    }
    if ([name isEqualToString:AKSelfTestControls]) {
        // On the main queue: it presses the home page's own controls and reads back what each
        // press produced, one turn at a time, and logs its verdict when the walk finishes.
        AKSelfTestRunControls(recorder);
        return;
    }
    if ([name isEqualToString:AKSelfTestInput]) {
        // On the main queue: the router asserts it, and these checks are synchronous, so there
        // is nothing to wait for and nothing is held up while they run.
        AKSelfTestOnMain(^{ AKSelfTestRunInput(recorder); });
        AKSelfTestLogVerdict(recorder, name);
        return;
    }
    if ([name isEqualToString:AKSelfTestMic]) {
        // Off the main queue: it sleeps for a second and a half and must not block the app.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AKSelfTestRunMic(recorder);
            AKSelfTestLogVerdict(recorder, name);
        });
        return;
    }
    if ([name isEqualToString:AKSelfTestVoice]) {
        // Off the main queue, necessarily: the app's speech callbacks are delivered *to* the main
        // queue, so a test that occupied it could never receive them.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AKSelfTestRunVoice(recorder);
            AKSelfTestLogVerdict(recorder, name);
        });
        return;
    }
    if ([name isEqualToString:AKSelfTestDictationTarget]) {
        // Off the main queue too: it waits for the guest to start, which happens on the main queue.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AKSelfTestRunDictationTarget(recorder);
            AKSelfTestLogVerdict(recorder, name);
        });
        return;
    }
    if ([name isEqualToString:AKSelfTestSpeechFile]) {
        // Off the main queue: it waits on the recogniser.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AKSelfTestRunSpeechFile(recorder);
            AKSelfTestLogVerdict(recorder, name);
        });
        return;
    }
    if ([name isEqualToString:AKSelfTestCurseForge]) {
        // Off the main queue: it waits on a network reply.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AKSelfTestRunCurseForge(recorder);
            AKSelfTestLogVerdict(recorder, name);
        });
        return;
    }
    if ([name isEqualToString:AKSelfTestForeverUI] || [name isEqualToString:AKSelfTestForeverUIClean]) {
        // Off the main queue: it writes and reads files in the Forever UI's own folder.
        BOOL clean = [name isEqualToString:AKSelfTestForeverUIClean];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (clean) AKSelfTestRunForeverUIClean(recorder);
            else AKSelfTestRunForeverUI(recorder);
            AKSelfTestLogVerdict(recorder, name);
        });
        return;
    }
    [recorder check:NO _:[NSString stringWithFormat:@"%@ is a self-test this build knows", name]];
    AKSelfTestLogVerdict(recorder, name);
}

NSString *AKSelfTestRequestedFromArguments(NSArray<NSString *> *arguments) {
    for (NSUInteger index = 0; index < arguments.count; index++) {
        NSString *argument = arguments[index];
        if ([argument hasPrefix:@"--selftest="]) return [argument substringFromIndex:@"--selftest=".length];
        if ([argument isEqualToString:@"--selftest"] && index + 1 < arguments.count) return arguments[index + 1];
    }
    return nil;
}
