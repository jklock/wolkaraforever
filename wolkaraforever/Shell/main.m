// UIKit launcher: keeps a library of unchanged macOS executables the user owns,
// starts them through the translation runtime in the user's chosen execution
// mode, and offers development checks in a separate Diagnostics menu.
#import <UIKit/UIKit.h>
// AVAudioSession, because the keep-alive for a running game is an active audio session and
// the one thing this device can prove without a voice is what that session is set to.
#import <AVFoundation/AVFoundation.h>
// SFSpeechRecognizer, because the speech permission is asked for here beside the microphone:
// iPadOS lists a privacy row in Settings only after the app has asked for it once.
#import <Speech/Speech.h>
#import "ShortGamePath.h"
#import "AppLibrary.h"
#import "CodeSize.h"
#import "Diagnostics.h"
#import "DiagnosticsViewController.h"
#import "ExecutionMode.h"
#import "ExternalJITDiagnostics.h"
#import "HostLifetimeDiagnostics.h"
#import "LibraryViewController.h"
#import "../Controller/ControllerInspector.h"
#import "../Controller/ControllerWindow.h"
#import "../Input/ControllerCommandIngress.h"
#import "../Input/InputRouter.h"
#import "../Voice/Dictation.h"
#import "../Voice/VoiceSettings.h"
// The bounded record of the keyboard/dictation feature, in one vocabulary. See the header for
// what may and may not appear in it.
#import "../Voice/KeyboardDictationEvents.h"
#import "../WoW/TouchContract.h"
#import "../WoW/InterfaceMode.h"
#import "../WoW/CASC.h"
#import "../WoW/BattleNetSavedPassword.h"
#import "../WoW/BattleNetSession.h"
#import "../WoW/WoWViewController.h"
#import "../WoW/BatterySaverPolicy.h"
#import "LaunchProgressView.h"
#import "NativeGuest.h"
#import "NativeCodeMemory.h"
#import "SignedFileProbe.h"
#import "StartupActivity.h"
#import "WolkaraForeverConfig.h"
#import "WolkaraForeverLog.h"
#import "GuestLogRotation.h"
#import "ProcessEnd.h"
#import "../../runtime/ProcessEnd.h"
#import "WolkaraForeverTheme.h"
#import "WKLocalization.h"
// Why the developer service refused, in the layer's own vocabulary. The sentence
// is localized below; the layer's English text is only the fallback for a key the
// tables do not carry yet.
#import "AuthorizationBlockedState.h"
// The checks the app can run on itself, on a device, for the two things a script cannot do:
// press a pad button and speak. See SelfTest.h.
#import "SelfTest.h"
#include "HostDiagnostics.h"
#include <errno.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>
#if TOLKARA_INTEGRATED_AUTH
#import "LocalAuthorization.h"
#import "Tolkara-Swift.h"
#endif

// The names, not the constants: the adapter is compiled into a signed dylib that this app
// does not link against, so a constant it defines cannot be referenced from here. These are
// AKTouchOwnedKeyUsagesDidChangeNotification and AKTouchOwnedKeyUsagesKey in
// wolkaraforever/Touch/TouchControls.h, and the wording is part of the contract between the two -
// the same arrangement as AKTouchGameTextInputDidAppear below.
// The Chat Composer's two crossings, by name for the same reason. They are
// AKChatComposerOpenNotification, AKChatComposerVoiceRequestNotification and
// AKChatComposerVoiceEventNotification in wolkaraforever/Touch/TouchControls.h, together with
// their userInfo keys.
static NSString *const AKChatComposerOpenNotification = @"AKChatComposerOpen";
static NSString *const AKChatComposerVoiceRequestNotification = @"AKChatComposerVoiceRequest";
static NSString *const AKChatComposerVoiceEventNotification = @"AKChatComposerVoiceEvent";
static NSString *const AKChatComposerSourceKey = @"source";
static NSString *const AKChatComposerActionKey = @"action";
static NSString *const AKChatComposerGenerationKey = @"generation";
static NSString *const AKChatComposerEventKey = @"event";
static NSString *const AKChatComposerTextKey = @"text";
static NSString *const AKChatComposerReasonKey = @"reason";
static NSString *const AKChatComposerPhaseKey = @"phase";
// Adapter -> app: what happened when the Composer was asked to open. It is
// AKChatComposerOpenResultNotification and AKChatComposerOutcomeKey in
// wolkaraforever/Touch/TouchControls.h, and the outcome is the adapter's word: "opened",
// "refused" or "classic-direct".
static NSString *const AKChatComposerOpenResultNotification = @"AKChatComposerOpenResult";
static NSString *const AKChatComposerOutcomeKey = @"outcome";
// The two settings the routing decision reads. AKChatDeliveryModeInForce/AKChatComposerIsAvailable
// in wolkaraforever/Chat/ChatComposer.h own the same keys; the Composer is in the compatibility
// library, so this file names them the way it names the notifications above.
static NSString *const AKChatDeliveryModeDefaultsKey = @"AKChatDeliveryMode";
static NSString *const AKChatComposerEnabledDefaultsKey = @"AKChatComposerEnabled";

@interface AKHostSceneDelegate : UIResponder <UIWindowSceneDelegate, TKLibraryViewControllerDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, strong) TKLaunchProgressView *launchProgress;
@property(nonatomic, strong) TKStartupActivityView *startupActivity;
@property(nonatomic, strong) UIButton *diagnosticsButton;
@property(nonatomic, strong) UINavigationController *navigation;
@property(nonatomic, strong) TKLibraryViewController *libraryController;
@property(nonatomic, strong) TKWoWViewController *wowController;
@property(nonatomic, strong) TKAppLibrary *library;
@property(nonatomic, strong, nullable) TKApp *launchingApp;
// The Composer's generation for the capture in flight: the answer to a request carries it back,
// and the Composer drops anything older than the session it is showing.
@property(nonatomic) NSUInteger chatComposerGeneration;
// iPadOS allows one guest startup per process; some checks also end it.
@property(nonatomic) BOOL sessionUsed;
// The debugger can take time to prepare each page. Do not start a guest while
// the background reservation owns the debugger exchange.
@property(nonatomic) BOOL externalJITReservationInProgress;
@property(nonatomic) BOOL startGuestAfterJITReservation;
// A plain launch (library shown, no development arguments): a game that
// closes cleanly ends the process so the next tap starts another app.
@property(nonatomic) BOOL uiSession;
@property(nonatomic) BOOL consumedImportArgument;
// This launch's execution mode and where it came from (logged; never a path).
@property(nonatomic) TKExecutionMode executionMode;
@property(nonatomic,copy) NSString *executionModeSource;
#if TOLKARA_INTEGRATED_AUTH
@property(nonatomic,strong) TKLocalAuthorization *localAuthorization;
// A development run's startup kind, kept while this iPad's Developer service prepares.
@property(nonatomic) BOOL nativeFullStartup;
@property(nonatomic) BOOL waitedForLocalService;
#endif
@end

// App profiles (profiles/*/profile.json, packaged into Guest/Profiles) name
// known applications and say where their files live under Documents. They
// carry no code and no app data; the library adds a profile's app when its
// files are present.
// WolkaraForever does not offer Steam. Drop any profile that asks for a Steam
// download or Steam Cloud sync, even if one is packaged into the app by mistake.
static NSArray<NSDictionary *> *NonSteamProfiles(NSString *directory) {
    NSMutableArray<NSDictionary *> *kept=[NSMutableArray array];
    for (NSDictionary *profile in [TKAppLibrary profilesInDirectory:directory]) {
        id download=profile[@"download"];
        BOOL steamDownload=[download isKindOfClass:NSDictionary.class] &&
            [download[@"service"] isEqual:@"steam"];
        if (steamDownload || profile[@"steamCloud"]) continue;
        [kept addObject:profile];
    }
    return kept;
}
static TKAppLibrary *OpenLibrary(void) {
    NSString *profiles=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Guest/Profiles"];
    NSString *storage=[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:@"Tolkara"];
    return [[TKAppLibrary alloc] initWithDocuments:TKDocumentsPath(@"") storage:storage profiles:NonSteamProfiles(profiles)];
}
// Starting apps needs compatibility
// libraries built for the imported executables (tools/install.sh).
// Generic ones count too: both ship libAKSupport.dylib.
static BOOL CanStartApps(void) {
    NSString *support=[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libAKSupport.dylib"];
    return [NSFileManager.defaultManager fileExistsAtPath:support];
}
// A guest may call _exit(0), bypassing atexit. Retain the product's clean-session
// marker on that path.
static void GuestExitObserver(int code, void *context) {
    (void)context;
    if (code) return;
    @autoreleasepool {
        AKTouchCrashGuardEndSession();
    }
}
static const char *ModeIdentifier(TKExecutionMode mode) { return (TKExecutionModeIdentifier(mode)?:@"none").UTF8String; }
// Files shows the app's Documents under its bundle name (Tolkara or TolkaraDiagnostics).
static NSString *FilesFolderName(void) {
    NSDictionary *info=NSBundle.mainBundle.infoDictionary; id name=info[@"CFBundleDisplayName"]?:info[@"CFBundleName"];
    return [name isKindOfClass:NSString.class] && [name length] ? name : @"this app";
}
static NSString *LocalSigningNeeds(NSString *sha256) {
    NSString *container=TKLocalSigningAppContainerDisplayPath(sha256)?:TKLocalSigningContainerDisplayPath();
    return WKLocalizedFormat(@"shell.localSigning.needs",container,FilesFolderName());
}
// Show the folder in Files so the user can put containers there.
static void PrepareLocalSigningFolder(void) {
    [NSFileManager.defaultManager createDirectoryAtPath:TKLocalSigningContainerPath(NSHomeDirectory()).stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:NULL];
}
// JIT enabled from outside, or an arena its enabler left.

// The execution modes as the chooser shows them. The identifiers, the saved setting and
// every log line keep the platform's own English names (TKExecutionModeName), because they
// are contract: the device matrix greps for them. Only the words a person reads are
// translated, and they are looked up here rather than in ExecutionMode.m so that file stays
// Foundation-only and unit-testable on the Mac.
static NSString *TKModeNameText(TKExecutionMode mode) {
    switch (mode) {
    case TKExecutionModeDeveloperService: return WKLocalized(@"mode.developerService");
    case TKExecutionModeLocalSigning: return WKLocalized(@"mode.localSigning");
    case TKExecutionModeExternalJIT: return WKLocalized(@"mode.externalJIT");
    case TKExecutionModeNone: break;
    }
    return @"";
}
static NSString *TKModeSummaryText(TKExecutionMode mode) {
    switch (mode) {
    case TKExecutionModeDeveloperService: return WKLocalized(@"mode.developerService.summary");
    case TKExecutionModeLocalSigning: return WKLocalized(@"mode.localSigning.summary");
    case TKExecutionModeExternalJIT: return WKLocalized(@"mode.externalJIT.summary");
    case TKExecutionModeNone: break;
    }
    return @"";
}
// Why a mode is not in this build. Decided from the build itself rather than by matching the
// platform's English sentence, so a reworded reason cannot slip through untranslated.
static NSString *TKModeUnavailableText(TKExecutionMode mode) {
    if (TKExecutionModeAvailable(mode,NULL)) return nil;
#if TOLKARA_INTEGRATED_AUTH
    if (mode==TKExecutionModeExternalJIT) return WKLocalized(@"mode.unavailable.tolkara");
#else
    if (mode==TKExecutionModeDeveloperService) return WKLocalized(@"mode.unavailable.diagnostics");
#endif
    return WKLocalized(@"mode.unavailable.none");
}

// Explicit execution-mode choice: equal buttons, neither highlighted nor
// recommended. The first choice cannot be dismissed without choosing.
@interface TKExecutionModeChooser : UIViewController
- (instancetype)initWithApp:(NSString *)app current:(TKExecutionMode)current cancellable:(BOOL)cancellable chosen:(void (^)(TKExecutionMode))chosen;
@end
@implementation TKExecutionModeChooser {
    NSString *_app; TKExecutionMode _current; BOOL _cancellable; void (^_chosen)(TKExecutionMode);
}
- (instancetype)initWithApp:(NSString *)app current:(TKExecutionMode)current cancellable:(BOOL)cancellable chosen:(void (^)(TKExecutionMode))chosen {
    if (!(self=[super initWithNibName:nil bundle:nil])) return nil;
    _app=app;_current=current;_cancellable=cancellable;_chosen=[chosen copy];
    self.modalPresentationStyle=UIModalPresentationFormSheet;
    self.modalInPresentation=!cancellable;
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    UILabel *title=[UILabel new], *line=[UILabel new];
    title.text=WKLocalizedFormat(@"mode.chooser.title",_app);
    title.font=[UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
    line.text=WKLocalized(@"mode.chooser.line");
    line.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    line.textColor=UIColor.secondaryLabelColor;
    for (UILabel *label in @[title,line]) { label.numberOfLines=0; label.adjustsFontForContentSizeCategory=YES; }
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[title,line]];
    stack.axis=UILayoutConstraintAxisVertical; stack.spacing=16;
    [stack setCustomSpacing:28 afterView:line];
    __weak TKExecutionModeChooser *weakSelf=self;
    for (NSNumber *each in @[@(TKExecutionModeDeveloperService),@(TKExecutionModeLocalSigning),@(TKExecutionModeExternalJIT)]) {
        TKExecutionMode mode=each.integerValue; NSString *unavailable=TKModeUnavailableText(mode);
        NSString *subtitle=TKModeSummaryText(mode);
        if (_cancellable && mode==_current) subtitle=WKLocalizedFormat(@"mode.chooser.current",subtitle);
        if (unavailable) subtitle=[subtitle stringByAppendingFormat:@"\n%@",unavailable];
        UIButtonConfiguration *configuration=UIButtonConfiguration.grayButtonConfiguration;
        configuration.title=TKModeNameText(mode); configuration.subtitle=subtitle;
        configuration.titleAlignment=UIButtonConfigurationTitleAlignmentLeading;
        configuration.titlePadding=8;
        configuration.contentInsets=NSDirectionalEdgeInsetsMake(20,20,20,20);
        configuration.titleTextAttributesTransformer=^NSDictionary<NSAttributedStringKey,id> *(NSDictionary<NSAttributedStringKey,id> *attributes) {
            NSMutableDictionary *result=attributes.mutableCopy; result[NSFontAttributeName]=[UIFont preferredFontForTextStyle:UIFontTextStyleTitle2]; return result;
        };
        configuration.subtitleTextAttributesTransformer=^NSDictionary<NSAttributedStringKey,id> *(NSDictionary<NSAttributedStringKey,id> *attributes) {
            NSMutableDictionary *result=attributes.mutableCopy; result[NSFontAttributeName]=[UIFont preferredFontForTextStyle:UIFontTextStyleBody]; return result;
        };
        UIButton *button=[UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            (void)action;[weakSelf choose:mode];
        }]];
        button.enabled=!unavailable;
        [stack addArrangedSubview:button];
    }
    if (_cancellable) {
        UIButtonConfiguration *configuration=UIButtonConfiguration.plainButtonConfiguration; configuration.title=WKLocalized(@"common.cancel");
        [stack addArrangedSubview:[UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            (void)action;[weakSelf.presentingViewController dismissViewControllerAnimated:YES completion:nil];
        }]]];
    }
    UIScrollView *scroll=[UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints=NO; stack.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:scroll]; [scroll addSubview:stack];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:32],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-32],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:32],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-32],
    ]];
}
- (void)choose:(TKExecutionMode)mode {
    if (_chosen) _chosen(mode);
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}
@end

@implementation AKHostSceneDelegate
- (UISceneWindowingControlStyle *)preferredWindowingControlStyleForScene:(UIWindowScene *)scene API_AVAILABLE(ios(26.0)) {
    (void)scene;
    return UISceneWindowingControlStyle.minimalStyle;
}
// Called on a background queue after UIKit has started.
static void ReserveExternalJITArena(void) {
    if (ng_arena_reserved() || !hd_debugger_attached() || !CanStartApps()) return;
    char *said=NULL; size_t length=0;
    FILE *exchange=open_memstream(&said,&length);
    bool reserved=ng_reserve_arena(exchange);
    if(exchange) {
        fclose(exchange);
        for(NSString *line in [@(said?:"") componentsSeparatedByString:@"\n"]) if(line.length) WKLog("jit",@"%@",line);
        free(said);
    }
    WKLog("jit",@"an arena was %s at launch",reserved?"reserved":"not reserved");
}
// What the installed games need, twice over, so that one installed or updated later in this
// session still fits. 0, for the usual size, when that is not known: other applications may
// bring libraries or a code pool of their own.
- (size_t)executableMemoryForInstalledGames {
    uint64_t largest=0;
    for (TKApp *app in self.library.apps) {
        NSString *path=[self.library executablePathForApp:app error:nil];
        uint64_t size=path ? tk_code_size(path.fileSystemRepresentation) : 0;
        if (!size || ![app.profile hasPrefix:@"wow"] || app.codePool || app.libraries.count) return 0;
        if (size>largest) largest=size;
    }
    const uint64_t step=16u*1024u*1024u;
    if (!largest || largest>1024u*1024u*1024u) return 0;
    return (size_t)((largest*2+step-1)/step*step);
}
- (void)reserveExecutableMemory {
    if (self.externalJITReservationInProgress || self.sessionUsed ||
        self.executionMode!=TKExecutionModeExternalJIT ||
        !TKExecutionModeAvailable(self.executionMode,NULL) ||
        ng_arena_reserved() || !hd_debugger_attached() || !CanStartApps()) return;
    self.externalJITReservationInProgress=YES;
    size_t request=[self executableMemoryForInstalledGames];
    ng_set_arena_request(request);
    WKLog("jit", @"preparing the External JIT arena in the background: %@",
          request ? [NSString stringWithFormat:@"%zu MiB for the installed games",request>>20] : @"the usual size");
    // Allow the scene to display its window before the debugger exchange.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        ReserveExternalJITArena();
        dispatch_async(dispatch_get_main_queue(),^{
            self.externalJITReservationInProgress=NO;
            if (self.startGuestAfterJITReservation) {
                self.startGuestAfterJITReservation=NO;
                [self performSelector:@selector(startGuest) withObject:nil afterDelay:0];
            }
        });
    });
}
// The touch adapter posts this when it has created the game's own text view. That view
// is the only thing dictation will type into, so it is registered here - where both the
// adapter's announcement and the voice module are in scope - rather than searched for.
- (void)gameTextInputAppeared:(NSNotification *)note {
    UIView *view = [note.object isKindOfClass:UIView.class] ? note.object : nil;
    [AKDictation setGameTextTarget:view];
    WKLog("voice", @"the game's text input is up; dictation will type into it");
    // The adapter draws the composer's language control and cannot read the settings itself:
    // the value is told to it as soon as the composer exists, not only when it next changes.
    [self publishSpeechLanguage];
}

// The composer's language control, which is recognition configuration rather than input: the
// only thing that crosses from the adapter is the stored spelling, and the setting validates it
// before storing. An unknown value migrates to System exactly as a hand-edited file does.
- (void)speechLanguageRequested:(NSNotification *)note {
    id stored = note.userInfo[@"stored"];
    AKVoiceSettings *settings = AKVoiceSettings.shared;
    settings.speechLanguage = [AKVoiceSettings speechLanguageForStoredValue:stored];
    WKLog("voice", @"speech language is now %@", [settings speechLanguageIdentifier] ?: @"system");
}

// What the adapter is shown. One bounded value, and the same spelling the file holds.
- (void)publishSpeechLanguage {
    NSString *stored = [AKVoiceSettings storedValueForSpeechLanguage:AKVoiceSettings.shared.speechLanguage];
    [NSNotificationCenter.defaultCenter postNotificationName:@"AKTouchSpeechLanguageDidChange"
                                                     object:nil
                                                   userInfo:@{@"stored": stored}];
}

// The last way out of a guest screen. The adapter's Leave game control first asks the guest
// itself to terminate, which is its own save-and-quit path; a guest may refuse, and the one
// that was measured did (`applicationShouldTerminate:` answered NSTerminateCancel). The
// adapter then asks whether to close WolkaraForever anyway, and this is the yes: flush what this
// session owns, say so, and end. Nothing in the guest is touched.
- (void)closeAfterGuestRefusedToQuit:(NSNotification *)note {
    (void)note;
    WKLog("host", @"the user chose to leave the game; closing WolkaraForever after the countdown");
    AKTouchCrashGuardEndSession();
    [self showClosingPage:WKLocalized(@"shell.leaving")];
}

// The microphone key on the layer's own keyboard. It asks for the same thing the mapped
// button does, so dictation does not depend on a system keyboard whose keys iPadOS may not
// be showing at all.
- (void)toggleDictationFromTouchKeyboard:(NSNotification *)note {
    (void)note;
    // Review mode: the same key is the Composer's entry. One owner of the draft, an explicit
    // Send, and no text typed into the guest by a recogniser.
    if ([self chatComposerTakesEntry]) {
        WKLog("voice", @"the keyboard's microphone key: the Chat Composer opens");
        [NSNotificationCenter.defaultCenter postNotificationName:AKChatComposerOpenNotification
                                                        object:nil
                                                      userInfo:@{AKChatComposerSourceKey: @1}];  // keyboard
        return;
    }
    AKDictation *dictation = AKDictation.shared;
    // The controls register the game's text view when the guest starts and it is the only
    // place a transcript can go. No target means no game to type into, so nothing is opened:
    // a microphone opened over a loading screen is the shape of bug that leaves it held.
    if (![AKDictation gameTextTarget]) {
        WKLog("voice", @"the keyboard's microphone key was pressed with no game text input to type into; nothing opened");
        return;
    }
    WKLog("voice", @"the keyboard's microphone key: dictation %@", dictation.listening ? @"stops" : @"starts");
    [dictation toggle];
}

// Whether the Composer is the route a microphone press and a mapped button take. The same two
// settings the Composer itself reads (see ChatComposer.h): the feature has its own flag, and an
// installation that predates the Composer keeps classic direct until someone chooses otherwise.
- (BOOL)chatComposerTakesEntry {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNumber *enabled = [defaults objectForKey:AKChatComposerEnabledDefaultsKey];
    if ([enabled isKindOfClass:NSNumber.class] && !enabled.boolValue) return NO;
    return [[defaults stringForKey:AKChatDeliveryModeDefaultsKey] isEqual:@"review"];
}

// The Composer asked for its capture to start or stop. The voice module is what knows how; the
// answer goes back by notification, with the generation the request carried, because the
// Composer drops anything older than the session it is showing.
- (void)chatComposerVoiceRequested:(NSNotification *)note {
    NSString *action = note.userInfo[AKChatComposerActionKey];
    NSNumber *generation = note.userInfo[AKChatComposerGenerationKey];
    AKDictation *dictation = AKDictation.shared;
    self.chatComposerGeneration = generation.unsignedIntegerValue;
    if (!dictation.composerHandler) {
        __weak AKHostSceneDelegate *weakSelf = self;
        dictation.composerHandler = ^(NSString *event, NSString *text, NSString *reason) {
            AKHostSceneDelegate *scene = weakSelf;
            if (!scene) return;
            // Never the words: the event, the generation it belongs to and (for a failure) the
            // diagnostic reason travel; the draft does not go into a log.
            [NSNotificationCenter.defaultCenter postNotificationName:AKChatComposerVoiceEventNotification
                                                            object:nil
                                                          userInfo:@{AKChatComposerEventKey: event,
                                                                     AKChatComposerTextKey: text ?: @"",
                                                                     AKChatComposerReasonKey: reason ?: @"",
                                                                     AKChatComposerGenerationKey: @(scene.chatComposerGeneration)}];
        };
    }
    if ([action isEqual:@"begin"]) {
        WKLog("voice", @"the Chat Composer asked for capture (generation %@)", generation);
        [dictation beginComposerCapture];
    } else {
        WKLog("voice", @"the Chat Composer asked for its capture to stop (generation %@)", generation);
        [dictation cancelComposerCapture];
    }
}

// What happened when a mapped button asked for the Composer. The ingress owns this event, so the
// filter (a mapped button only) and the millisecond boundary live beside the command path they
// measure rather than here - which is also what lets the fixture assert them.
- (void)chatComposerOpenFinished:(NSNotification *)note {
    NSNumber *source = note.userInfo[AKChatComposerSourceKey];
    NSString *outcome = note.userInfo[AKChatComposerOutcomeKey];
    if (![outcome isKindOfClass:NSString.class]) outcome = @"unknown";
    [AKControllerCommandIngress traceComposerOpenOutcome:outcome source:source.integerValue];
}

// The draft editor's composition, announced by the adapter because it is a dylib this app does
// not link. Only the phase arrives - never the composed text, never the marked range - and only
// the phase is recorded. This is the app-side half of the bounded `keyboard-dictation` record;
// the recogniser half is written by the dictation object.
- (void)draftCompositionChanged:(NSNotification *)note {
    NSString *phase = [note.userInfo[@"phase"] isKindOfClass:NSString.class] ? note.userInfo[@"phase"] : nil;
    if ([phase isEqualToString:@"commit"]) AKKDLog(@"composition.commit");
    else if ([phase isEqualToString:@"cancel"]) AKKDLog(@"composition.cancel");
}

// What the adapter needs to know, and the only thing it can be told: which keys are the
// user's, so the guest does not see them. Sent on every change to the settings - a mapping,
// the switch, or voice going off - because each of those changes the answer.
// What the app's own audio session is set to, for the same reason the dictation flags are
// printed: the keep-alive for a running game is an audio session set for playback, and what a
// dictation session must never leave behind is a recording one. Nothing on this device proved
// either until this was logged. `mic=1` is a session this app is recording on; that is the one
// the matrix refuses to see.
//
// The activation state is deliberately not in the line: iOS does not let AVAudioSession be
// asked whether the session is active - which is the same limitation `Dictation.m` names when
// it says its restore path puts the category back and does not claim to have restored the
// session. The device build failed on the first version of this that tried, which is how the
// line was corrected: what can be read is the category, the mode and whether it is a
// recording one.
static NSString *AKAudioStateDescription(void) {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSString *category = [session.category stringByReplacingOccurrencesOfString:@"AVAudioSessionCategory" withString:@""];
    BOOL recording = [session.category isEqualToString:AVAudioSessionCategoryRecord] ||
                     [session.category isEqualToString:AVAudioSessionCategoryPlayAndRecord];
    return [NSString stringWithFormat:@"%@/%@ mic=%d", category, session.mode, (int)recording];
}

// Apple's documented first step, and this app has never taken it.
//
// Until now the microphone was only ever asked for as a side effect of activating a recording session.
// That is how a permission ends up *recorded* as granted while the process is not actually authorised
// to capture: the session still activates, the input still reports available, and every sample comes
// back as zero. Asking explicitly, once, here - where there is a user in front of a UI to answer the
// prompt - is the step that puts the permission and the process in agreement.
//
// It lives here rather than in the dictation object because the dictation object is what the voice test
// harness drives, and a prompt request there never returns in a process with no UI to show it.
- (void)askForTheMicrophoneOnce {
    static BOOL asked = NO;
    if (asked) return;
    asked = YES;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    switch (session.recordPermission) {
    case AVAudioSessionRecordPermissionGranted:
        WKLog("audio", @"microphone permission: already granted, nothing to ask");
        return;
    case AVAudioSessionRecordPermissionDenied:
        WKLog("audio", @"microphone permission: refused; Settings > Privacy & Security > Microphone must allow this app");
        return;
    case AVAudioSessionRecordPermissionUndetermined:
        break;
    }
    WKLog("audio", @"microphone permission: asking, because it has never been asked");
    if (@available(iOS 17.0, *)) {
        [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {
            WKLog("audio", @"microphone permission: %@ after asking", granted ? @"granted" : @"refused");
        }];
    } else {
        [session requestRecordPermission:^(BOOL granted) {
            WKLog("audio", @"microphone permission: %@ after asking", granted ? @"granted" : @"refused");
        }];
    }
}

// Speech recognition is a permission of its own, and iPadOS lists it in this app's Settings only
// after the app has asked for it. Asking only when dictation starts left the Settings page
// showing Microphone and nothing else - reported on 2026-10-22, after an install put both back
// to "not determined" - so the permissions row opened a page where the half it names by
// "Speech" did not exist. It is asked for here, once, beside the microphone, and the answer is
// in the log so a missing row is a fact rather than a puzzle: a reinstall can reset both.
- (void)askForSpeechOnce {
    static BOOL asked = NO;
    if (asked) return;
    asked = YES;
    SFSpeechRecognizerAuthorizationStatus status = SFSpeechRecognizer.authorizationStatus;
    switch (status) {
        case SFSpeechRecognizerAuthorizationStatusAuthorized:
            WKLog("audio", @"speech permission: already granted, nothing to ask");
            return;
        case SFSpeechRecognizerAuthorizationStatusNotDetermined:
            break;
        default:
            WKLog("audio", @"speech permission: refused (status %ld); Settings > Privacy & Security > Speech Recognition must allow this app",
                  (long)status);
            return;
    }
    WKLog("audio", @"speech permission: asking, because it has never been asked");
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus result) {
        WKLog("audio", @"speech permission: status %ld after asking", (long)result);
    }];
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    (void)scene;
    // What state everything is in when the app is allowed to act again, so "nothing is left
    // running" is a fact in the log rather than an assumption. The device matrix reads these
    // lines back off the iPad after backgrounding it for real.
    WKLog("host", @"foreground: dictation=%ld listening=%d learning=%d audio=%@",
          (long)AKDictation.shared.state, (int)AKDictation.shared.listening,
          (int)AKInputRouter.shared.learning, AKAudioStateDescription());
    [self askForTheMicrophoneOnce];
    [self askForSpeechOnce];
    [self reserveExecutableMemory];
    WKHostLifetimeDiagnosticsCheckpoint(@"lifecycle-foreground");
    if (self.executionMode==TKExecutionModeExternalJIT) WKExternalJITDiagnosticsCheckpoint(@"lifecycle-foreground");
}

// Both of these can arrive, in either order, depending on why the app went away, so both are
// handled rather than one being trusted to imply the other.
- (void)sceneWillResignActive:(UIScene *)scene {
    (void)scene;
    [self leftTheForeground:@"resigning active"];
}
- (void)sceneDidEnterBackground:(UIScene *)scene {
    (void)scene;
    [self leftTheForeground:@"in the background"];
}

- (void)leftTheForeground:(NSString *)why {
    WKHostLifetimeDiagnosticsCheckpoint([@"lifecycle-" stringByAppendingString:why]);
    if (self.executionMode==TKExecutionModeExternalJIT)
        WKExternalJITDiagnosticsCheckpoint([@"lifecycle-" stringByAppendingString:why]);
    // The microphone is closed here, rather than left to the dictation's own background
    // observer, for two reasons - and the audit found the second. An app that resigns active
    // without ever entering the background still has an open microphone, and the sentence
    // below used to be printed while the microphone was still open: a record that claimed
    // something had happened before it had. Ending it first makes both the sentence and the
    // state printed underneath it true, and the state is printed *after* the close.
    if (AKDictation.shared.listening) {
        [AKDictation.shared cancel];
        WKLog("host", @"the microphone was open when the app went away; it has been closed");
    }
    // The app-level record of the transition. The audio session is in it because the
    // keep-alive for a running game is an active session, and because "nothing was left
    // recording" is a claim the device can now check without anyone speaking.
    WKLog("host", @"%@: dictation=%ld listening=%d learning=%d audio=%@",
          why, (long)AKDictation.shared.state, (int)AKDictation.shared.listening,
          (int)AKInputRouter.shared.learning, AKAudioStateDescription());
    // The router does this itself on the same notification. Doing it here as well costs
    // nothing and means the shell does not depend on that observer existing.
    [AKInputRouter.shared cancelLearning];
}
- (void)receivedMemoryWarning:(NSNotification *)notification {
    (void)notification;
    WKHostLifetimeDiagnosticsCheckpoint(@"memory-warning");
    WKHostLifetimeDiagnosticsMemory(@"warning");
    if (self.executionMode==TKExecutionModeExternalJIT) {
        WKExternalJITDiagnosticsCheckpoint(@"memory-warning");
        WKExternalJITDiagnosticsMemory(@"warning");
    }
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
    static BOOL started;
    if (started) return;
    started = YES;
    // The user's choices, read back from the config file before anything asks for
    // one: the edition, the language, the mapped button and the dictionary are all
    // restored here rather than re-entered after an update. See WolkaraForeverConfig.h.
    NSDictionary *saved=[NSFileManager.defaultManager attributesOfItemAtPath:TKWolkaraForeverConfig.shared.path error:NULL];
    WKLog("config", @"%@ is %@", TKWolkaraForeverConfig.shared.path,
          saved ? [NSString stringWithFormat:@"%llu bytes", saved.fileSize] : @"not there yet");
    [TKWolkaraForeverConfig.shared load];
    NSArray<NSString *> *arguments=NSProcessInfo.processInfo.arguments;
    // WolkaraForever: report what the controller has and what it does, so pad input is
    // measured rather than assumed. It reads only, and never consumes an input.
    [AKControllerInspector.shared begin];
    // Any button, on any controller, starts and stops dictation - but only the button
    // the user mapped, and only while they have the feature switched on. The router
    // asks the settings for the trigger and gets nil unless both are true, so there is
    // no path here that acts on an input nobody chose.
    AKInputRouter.shared.onTrigger = ^(AKTrigger *trigger, AKInputEvent *event) {
        (void)event;
        WKLog("voice", @"input trigger pressed: %@", [trigger summary]);
        if ([self chatComposerTakesEntry]) {
            // Review mode: the same press opens the Composer, which owns the draft and the send.
            [NSNotificationCenter.defaultCenter postNotificationName:AKChatComposerOpenNotification
                                                            object:nil
                                                          userInfo:@{AKChatComposerSourceKey: @2,  // controller
                                                                     AKChatComposerPhaseKey: @"began"}];
            return;
        }
        [AKDictation.shared toggle];
    };
    AKInputRouter.shared.onTriggerBegan = ^(AKTrigger *trigger, AKInputEvent *event) {
        (void)event;
        WKLog("voice", @"input trigger began: %@", [trigger summary]);
        if ([self chatComposerTakesEntry]) {
            // Hold or toggle, the press means one Composer and one microphone start; the routing
            // rule itself is unchanged, which is what keeps the timing boundary the same.
            [NSNotificationCenter.defaultCenter postNotificationName:AKChatComposerOpenNotification
                                                            object:nil
                                                          userInfo:@{AKChatComposerSourceKey: @2,
                                                                     AKChatComposerPhaseKey: @"began"}];
            return;
        }
        [AKDictation.shared begin];
    };
    AKInputRouter.shared.onTriggerEnded = ^(AKTrigger *trigger, AKInputEvent *event) {
        (void)event;
        WKLog("voice", @"input trigger ended: %@", [trigger summary]);
        if ([self chatComposerTakesEntry]) {
            // The release ends the capture and leaves the words in the draft: it never sends.
            [NSNotificationCenter.defaultCenter postNotificationName:AKChatComposerOpenNotification
                                                            object:nil
                                                          userInfo:@{AKChatComposerSourceKey: @2,
                                                                     AKChatComposerPhaseKey: @"ended"}];
            return;
        }
        [AKDictation.shared end];
    };    // Something the user needs to know about the microphone: a refused permission, a
    // device that cannot recognise speech on its own, a session that would not start.
    AKDictation.shared.problemHandler = ^(NSString *message) {
        WKLog("voice", @"dictation problem: %@", message);
    };
    // The game's own text view announces itself when the touch adapter creates it, and
    // that is what dictation types into. By name rather than by constant: the adapter
    // lives in translation/AppKit and this file in launcher/App, and neither can include
    // the other without spelling out the prepared tree's layout. The constant is
    // AKTouchGameTextInputDidAppearNotification in wolkaraforever/Touch/TouchControls.h.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(gameTextInputAppeared:)
                                               name:@"AKTouchGameTextInputDidAppear" object:nil];
    // The other end of the adapter's Leave game control: the guest would not close, the user
    // chose to close WolkaraForever, and the session's own flush happens here. The constant is
    // AKTouchCloseAppNotification in wolkaraforever/Touch/TouchControls.h, spelled out for the same
    // reason as the notification above.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(closeAfterGuestRefusedToQuit:)
                                               name:@"AKTouchCloseAppNotification" object:nil];
    // The microphone key on the layer's own keyboard: AKTouchDictationToggleNotification in
    // wolkaraforever/Touch/TouchControls.h, spelled out for the same reason as the two above.
    // The keyboard module cannot include the voice module, and this is where they meet.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(toggleDictationFromTouchKeyboard:)
                                               name:@"AKTouchDictationToggleNotification" object:nil];
    // The Chat Composer's capture, in both directions. The Composer is compiled into the
    // compatibility library, so it asks and is answered by name; the voice module is here.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(chatComposerVoiceRequested:)
                                               name:AKChatComposerVoiceRequestNotification object:nil];
    // The answer to a Composer open, which arrives before the press handler returns. Only a
    // mapped button's outcome is this feature's to report; the toolbar and the keyboard are the
    // adapter's own entry points and already say so in its log.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(chatComposerOpenFinished:)
                                               name:AKChatComposerOpenResultNotification object:nil];
    // The draft editor's composition: AKTouchDraftCompositionDidChangeNotification in
    // wolkaraforever/Touch/TouchControls.h, spelled out for the same reason as the others.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(draftCompositionChanged:)
                                               name:@"AKTouchDraftCompositionDidChange" object:nil];
    // The composer's language control: AKTouchSpeechLanguageRequestNotification in
    // wolkaraforever/Touch/TouchControls.h, spelled out for the same reason.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(speechLanguageRequested:)
                                               name:@"AKTouchSpeechLanguageRequest" object:nil];
    // Tell the adapter which keys are the user's, so it can swallow them before the guest
    // sees them. Every change to the settings re-publishes: a mapping, the switch on the page
    // and switching voice off all change the answer. Published rather than asked because the
    // adapter is a dylib - it cannot call in here, and it must not have to.
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(publishSpeechLanguage)
                                               name:AKVoiceSettingsDidChangeNotification
                                             object:nil];
    [self publishSpeechLanguage];
    [AKInputRouter.shared begin];
    if([arguments containsObject:@"--inspect-controller"]) {
        [AKControllerInspector.shared showPanel:YES];
        WKLog("host", @"controller inspector panel on");
    }
    // A self-test asked for on the command line. It runs once this method has returned, so the
    // scene is up and the run loop is turning - the dictation checks pump it. The verdict is
    // written to the app's own log, which is where the device matrix reads it, and nothing in
    // the UI can reach this. See SelfTest.h for why it exists.
    NSString *selfTest=AKSelfTestRequestedFromArguments(arguments);
    if (selfTest) dispatch_async(dispatch_get_main_queue(), ^{ AKRunSelfTest(selfTest); });
    // The WolkaraForever resolver: an explicit argument, the user's saved choice and the
    // build's TOLKARA_MODE win, and a build with none of them falls back to the route it
    // includes. Without that last step a plain launch stays at no mode, and a completed
    // download ends at a disabled "Startup unavailable".
    NSString *source=nil;
    NSString *saveProblem=nil;
    if(TKExecutionModeApplySaveArgument(arguments,NSUserDefaults.standardUserDefaults,&saveProblem))
        self.executionMode=TKWolkaraForeverExecutionMode(arguments,NSUserDefaults.standardUserDefaults,
            [NSBundle.mainBundle objectForInfoDictionaryKey:TKExecutionModePreselectionKey],&source);
    else { self.executionMode=TKExecutionModeNone;source=saveProblem; }
    self.executionModeSource=source;
    // A mode selected after main (or while debugging) still needs the local ranges.
    if (self.executionMode==TKExecutionModeLocalSigning || self.executionMode==TKExecutionModeDeveloperService)
        nc_reserve_low_ranges();
    WKLog("host", @"execution mode=%s source=%@", ModeIdentifier(self.executionMode), source ?: @"none");
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(receivedMemoryWarning:)
        name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    // Any Local signing launch makes the container folder, so a fresh install
    // can receive containers (tools/install.sh launches once if needed).
    if (self.executionMode==TKExecutionModeLocalSigning) PrepareLocalSigningFolder();
    self.window = [[AKControllerWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
#if TARGET_OS_SIMULATOR
    // Exercise the shipping presentation on a real scene, with no guest/library/provider
    // preparation. The already scheduled self-test starts after this method returns.
    if ([selfTest isEqualToString:AKSelfTestHostPresentation]) {
        self.window.rootViewController = [self statusController];
        [self.window makeKeyAndVisible];
        return;
    }
#endif
    self.library = OpenLibrary();
#if TOLKARA_INTEGRATED_AUTH
    (void)[TKEnrollmentImport prepare];
    // A reinstall deletes this app's container but not its Keychain: the trust
    // pin survives and the marker beside it does not, so before this launch
    // anything asks "is this iPad enrolled" the two are put back in agreement.
    // Idempotent, and it states only an outcome - never a device identifier, a
    // fingerprint or pairing material. See Bridge/EnrollmentReference.swift.
    WKLog("enrollment", @"%@", [WKEnrollmentReference prepare]);
    self.localAuthorization=[TKLocalAuthorization new];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(arenaWillPrepare:)
        name:TKLocalArenaWillPrepare object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(arenaDidPrepare:)
        name:TKLocalArenaDidPrepare object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(localServiceWaiting:)
        name:TKLocalServiceWaiting object:nil];
#endif
    // A plain launch (no arguments, or only a per-launch --execution-mode)
    // shows the WoW home. Any other launch is a development run from
    // tools/: keep its plain status screen and behaviour.
    BOOL plain=YES, previewAddons=[arguments containsObject:@"--addons-preview"];
    // The Render profile self-test presses a row on the home page, so the home page has to be
    // the page the app shows; every other non-plain argument keeps the plain status screen and
    // the development behaviour. It is the one self-test that needs the real UI, and it needs
    // nothing else - see wolkaraforever/Shell/SelfTest.h.
    // The self-tests that read the real home page need it to be the page the app shows:
    // render-profile presses its rows, and language reads its headings in both languages.
    BOOL homeSelfTest=[arguments containsObject:[@"--selftest=" stringByAppendingString:AKSelfTestRenderProfile]]
                   || [arguments containsObject:[@"--selftest=" stringByAppendingString:AKSelfTestLanguage]]
                   || [arguments containsObject:[@"--selftest=" stringByAppendingString:AKSelfTestAddonsPage]]
                   || [arguments containsObject:[@"--selftest=" stringByAppendingString:AKSelfTestProvider]]
                   || [arguments containsObject:[@"--selftest=" stringByAppendingString:AKSelfTestControls]];
    for(NSUInteger i=1;i<arguments.count;i++) if(![arguments[i] hasPrefix:TKExecutionModeArgumentPrefix] &&
        ![arguments[i] isEqualToString:TKExecutionModeSaveArgument] &&
        ![arguments[i] isEqualToString:@"--addons-preview"] &&
        !(homeSelfTest && [arguments[i] hasPrefix:@"--selftest"])) plain=NO;
    if (plain) {
        self.uiSession=YES;
        self.libraryController=[[TKLibraryViewController alloc] initWithLibrary:self.library];
        self.libraryController.delegate=self;
        // An unusable per-launch mode or preselection never falls back; say so.
        if (TKExecutionModeSourceIsInvalid(source))
            self.libraryController.notice=[NSString stringWithFormat:@"Execution mode not set: %@. Choose one with Execution Mode before starting an app.",source];
        self.wowController=[[TKWoWViewController alloc] initWithLibrary:self.library];
        self.wowController.executionMode=self.executionMode;
        __weak AKHostSceneDelegate *weakSelf=self;
        self.wowController.startApp=^(TKApp *app) {
            AKHostSceneDelegate *host=weakSelf;
            [host libraryViewController:host.libraryController startApp:app];
        };
        self.wowController.showDiagnostics=^{ [weakSelf showDiagnostics]; };
        self.navigation=[[UINavigationController alloc] initWithRootViewController:self.wowController];
        self.window.rootViewController=self.navigation;
        [self.window makeKeyAndVisible];
        [self reserveExecutableMemory];
        if (previewAddons) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6*NSEC_PER_SEC)),
                                          dispatch_get_main_queue(), ^{ [weakSelf.wowController previewAddonBrowser]; });
        WKLog("ui", @"home: the launcher is up (mode=%s source=%@)",
              ModeIdentifier(self.executionMode), self.executionModeSource ?: @"none");
        // The public home has one startup route and no execution-mode chooser.
        return;
    }
    self.window.rootViewController = [self statusController];
    WKLog("ui", @"not a plain launch: the status screen, not the home page (arguments=%@)",
          [arguments componentsJoinedByString:@" "]);
    // Development runs can prepare for minutes before a guest starts; Auto-Lock must not end them.
    UIApplication.sharedApplication.idleTimerDisabled=YES;
    self.status.text = @"Preparing original guest executable…";
    [self.window makeKeyAndVisible];
    [self reserveExecutableMemory];
    // Timer callout, not dispatch_async: the guest never returns from main(), and a
    // main-queue block that never returns would wedge the main dispatch queue.
    [self performSelector:@selector(startGuest) withObject:nil afterDelay:0];
}
- (UIViewController *)statusController {
    UIViewController *controller = [UIViewController new];
    controller.view.backgroundColor = UIColor.systemBackgroundColor;
    self.status = [UILabel new];
    self.status.numberOfLines = 0;
    self.status.font = [UIFont monospacedSystemFontOfSize:18 weight:UIFontWeightRegular];
    self.status.translatesAutoresizingMaskIntoConstraints = NO;
    [controller.view addSubview:self.status];
    self.launchProgress = [TKLaunchProgressView new];
    self.launchProgress.translatesAutoresizingMaskIntoConstraints = NO;
    [controller.view addSubview:self.launchProgress];
    self.startupActivity = [TKStartupActivityView new];
    self.startupActivity.translatesAutoresizingMaskIntoConstraints = NO;
    [controller.view addSubview:self.startupActivity];
    self.diagnosticsButton=[UIButton buttonWithType:UIButtonTypeSystem];
    [self.diagnosticsButton setTitle:WKLocalized(@"home.diagnostics") forState:UIControlStateNormal];
    [self.diagnosticsButton addTarget:self action:@selector(showDiagnostics) forControlEvents:UIControlEventTouchUpInside];
    self.diagnosticsButton.translatesAutoresizingMaskIntoConstraints=NO;
    self.diagnosticsButton.hidden=YES;
    [controller.view addSubview:self.diagnosticsButton];
    [NSLayoutConstraint activateConstraints:@[
        [self.status.leadingAnchor constraintEqualToAnchor:controller.view.safeAreaLayoutGuide.leadingAnchor constant:32],
        [self.status.trailingAnchor constraintEqualToAnchor:controller.view.safeAreaLayoutGuide.trailingAnchor constant:-32],
        [self.status.centerYAnchor constraintEqualToAnchor:controller.view.centerYAnchor],
        [self.launchProgress.topAnchor constraintEqualToAnchor:self.status.bottomAnchor constant:20],
        [self.launchProgress.leadingAnchor constraintEqualToAnchor:self.status.leadingAnchor],
        [self.startupActivity.topAnchor constraintEqualToAnchor:self.launchProgress.bottomAnchor constant:12],
        [self.startupActivity.leadingAnchor constraintEqualToAnchor:self.status.leadingAnchor],
        [self.startupActivity.trailingAnchor constraintEqualToAnchor:self.status.trailingAnchor],
        [self.diagnosticsButton.topAnchor constraintEqualToAnchor:self.startupActivity.bottomAnchor constant:24],
        [self.diagnosticsButton.centerXAnchor constraintEqualToAnchor:controller.view.centerXAnchor],
    ]];
    return controller;
}
// Ends with the status screen in front; the library cannot come back because
// this process can no longer start an app.
- (void)showStatusScreen {
    if (!self.navigation) return;
    if (self.wowController) {
        [self.wowController beginStartup];
        self.status=self.wowController.startupStatusLabel;
        self.launchProgress=self.wowController.launchProgress;
        self.startupActivity=nil; // Technical activity remains available in logs.
        self.diagnosticsButton=self.wowController.diagnosticsButton;
        return;
    }
    UIViewController *controller=[self statusController];
    controller.navigationItem.hidesBackButton=YES;
    [self.navigation setNavigationBarHidden:YES animated:NO];
    [self.navigation pushViewController:controller animated:YES];
}
- (void)showStartStopped {
    [self.launchProgress stop];
    [self stopStartupActivity];
    self.diagnosticsButton.hidden=NO;
    if (self.wowController) [self.wowController finishStartupWithMessage:self.status.text failed:YES];
    UIApplication.sharedApplication.idleTimerDisabled=NO;
}
- (void)endSession:(NSString *)reason {
    self.sessionUsed=YES;
    self.libraryController.notice=reason;
    self.wowController.sessionUsed=YES;
}

// A known guest failure is surfaced here, where the user can see the actual
// error and choose a safe repair. The next process owns the repair because a
// native guest session is deliberately single-use.
- (void)presentDamagedInstallationRecovery:(NSString *)guestMessage {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:WKLocalized(@"shell.repairRequired.title")
        message:WKLocalizedFormat(@"shell.repairRequired.message",guestMessage)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"shell.repairRequired.action") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WoWInstallRequested.wowf"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WoWRepairRequested.wowf"];
        WKLog(@"wow", @"user accepted repair after guest reported damaged installation");
        exit(0);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.action.close") style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        (void)action; exit(0);
    }]];
    UIViewController *presenter=self.wowController ?: self.window.rootViewController;
    WKPreparePopupForPresentation(alert,presenter.view);
    [presenter presentViewController:alert animated:YES completion:^{ WKConstrainPopupToScreen(alert,presenter.view); }];
}

#pragma mark Execution mode

// The mode chooser over whatever is showing. When app is given, its start
// continues once the mode is chosen.
- (void)chooseExecutionMode:(BOOL)cancellable forApp:(TKApp *)app {
    if ([self.window.rootViewController.presentedViewController isKindOfClass:TKExecutionModeChooser.class]) return;
    __weak AKHostSceneDelegate *weakSelf=self;
    TKExecutionModeChooser *chooser=[[TKExecutionModeChooser alloc] initWithApp:app.name?:@"the game"
        current:self.executionMode cancellable:cancellable chosen:^(TKExecutionMode mode) {
        TKExecutionModeSave(NSUserDefaults.standardUserDefaults,mode);
        weakSelf.executionMode=mode;weakSelf.executionModeSource=@"chosen";
        weakSelf.wowController.executionMode=mode;
        fprintf(stderr,"[host] execution mode=%s source=chosen\n",ModeIdentifier(mode));
        weakSelf.libraryController.notice=nil;
        if (mode==TKExecutionModeLocalSigning) PrepareLocalSigningFolder();
        if (app) [weakSelf libraryViewController:weakSelf.libraryController startApp:app];
    }];
    [self.window.rootViewController presentViewController:chooser animated:YES completion:nil];
}
// Cancellable once a mode is chosen; the first choice cannot be skipped.
- (void)changeExecutionMode { [self chooseExecutionMode:self.executionMode!=TKExecutionModeNone forApp:nil]; }

#pragma mark Library

// --app=<identifier> selects an app for development runs (the library UUID or
// its profile id); otherwise the most recently started one (or a profile app)
// is used. Discovery runs first: on a fresh launch nothing has populated the
// library yet.
- (TKApp *)appFromArguments {
    [self.library discover];
    for (NSString *argument in NSProcessInfo.processInfo.arguments) {
        if (![argument hasPrefix:@"--app="]) continue;
        NSString *requested=[argument substringFromIndex:6];
        TKApp *app=[self.library appWithIdentifier:requested];
        if (app) return app;
        for (TKApp *candidate in self.library.apps) if ([candidate.profile isEqualToString:requested]) return candidate;
        return nil;
    }
    return self.library.defaultApp;
}
- (void)libraryViewController:(TKLibraryViewController *)controller startApp:(TKApp *)app {
    (void)controller;
    if (self.externalJITReservationInProgress) {
        [self alert:WKLocalized(@"shell.jit.title") message:WKLocalized(@"shell.preparingToRun")];
        return;
    }
    if (!CanStartApps()) {
        // A build with no compatibility libraries at all checks the loader only.
        [self libraryViewController:controller checkApp:app];
        return;
    }
    // Starting an app uses the chosen execution mode. Without one the user
    // must choose first (not skippable), then the start continues.
    if (!self.executionMode) { [self chooseExecutionMode:NO forApp:app]; return; }
    NSString *unavailable=nil;
    if (!TKExecutionModeAvailable(self.executionMode,&unavailable)) { [self alert:@"Execution Mode Unavailable" message:unavailable]; return; }
    // Battery Saver's two choices apply to this launch and no other. The snapshot is taken
    // here - immediately before a guest is started, in the one method every start goes
    // through, including the execution-mode chooser's continuation - so a later change to the
    // submenu waits for the next launch rather than resizing the session under the player.
    AKBatterySaverCommitLaunchSnapshot();
    WKLog("ui", @"battery saver: this launch is mode=%@ frame=%@ afk=%ld min",
          AKBatterySaverLaunchEnabled()?@"on":@"off (full performance)",
          AKBatterySaverFrameLimitStoredName(AKBatterySaverLaunchFrameLimit()),
          (long)AKBatterySaverLaunchAFKMinutes());
    if (self.executionMode==TKExecutionModeLocalSigning) { [self launchLocalSigningApp:app]; return; }
    if (self.executionMode==TKExecutionModeExternalJIT) { [self launchExternalJITApp:app]; return; }
#if TOLKARA_INTEGRATED_AUTH
    [self launchLocalApp:app];
#endif
}
- (void)libraryViewController:(TKLibraryViewController *)controller checkApp:(TKApp *)app {
    (void)controller;
    TKReportViewController *report=[[TKReportViewController alloc] initWithTitle:app.name file:nil];
    report.text=WKLocalized(@"shell.checkingLoader");
    [self.navigation pushViewController:report animated:YES];
    NSError *error=nil;
    NSString *path=[self.library executablePathForApp:app error:&error];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSString *message=TKLoaderCheck(path,error.localizedDescription);
        dispatch_async(dispatch_get_main_queue(),^{ report.text=message; });
    });
}
- (void)libraryViewControllerShowDiagnostics:(TKLibraryViewController *)controller {
    (void)controller;
    [self showDiagnostics];
}
- (void)libraryViewControllerShowExecutionMode:(TKLibraryViewController *)controller {
    (void)controller;
    [self changeExecutionMode];
}
- (void)alert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.ok") style:UIAlertActionStyleDefault handler:nil]];
    [self.window.rootViewController presentViewController:alert animated:YES completion:nil];
}

#pragma mark Diagnostics

- (void)showDiagnostics {
    TKDiagnosticsViewController *diagnostics=[[TKDiagnosticsViewController alloc] initWithSections:[self diagnosticSections]];
    __weak AKHostSceneDelegate *weakSelf=self;
    diagnostics.sessionEnding=^{
        [weakSelf endSession:WKLocalized(@"shell.diagnosticUsedSession")];
    };
    if (self.navigation && self.window.rootViewController==self.navigation) {
        [self.navigation setNavigationBarHidden:NO animated:YES];
        [self.navigation pushViewController:diagnostics animated:YES];
        return;
    }
    UINavigationController *navigation=[[UINavigationController alloc] initWithRootViewController:diagnostics];
    diagnostics.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
        primaryAction:[UIAction actionWithHandler:^(UIAction *action) { (void)action; [navigation dismissViewControllerAnimated:YES completion:nil]; }]];
    [self.window.rootViewController presentViewController:navigation animated:YES completion:nil];
}
- (NSArray<TKDiagnosticSection *> *)diagnosticSections {
    NSMutableArray *sections=[NSMutableArray new];
    TKAppLibrary *library=self.library;
    [sections addObject:[TKDiagnosticSection sectionWithTitle:WKLocalized(@"diag.runtime.title") footer:WKLocalized(@"diag.runtime.footer") items:@[
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.host.title") detail:WKLocalized(@"diag.host.detail") run:^(TKDiagnosticReport report) {
            report(TKHostDiagnosticsReport(),YES);
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.loader.title") detail:WKLocalized(@"diag.loader.detail") run:^(TKDiagnosticReport report) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                [library discover];
                TKApp *app=library.defaultApp;
                NSError *error=nil;
                NSString *path=app ? [library executablePathForApp:app error:&error] : nil;
                NSString *message=TKLoaderCheck(path,app ? error.localizedDescription : WKLocalized(@"diag.addAppFirst"));
                report(app ? [NSString stringWithFormat:@"%@\n\n%@",app.name,message] : message,YES);
            });
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.cpu.title") detail:WKLocalized(@"diag.cpu.detail") run:^(TKDiagnosticReport report) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ report(TKCPUProbeReport(),YES); });
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.signed.title") detail:WKLocalized(@"diag.signed.detail") run:^(TKDiagnosticReport report) {
            report(TKSignedCacheProbeReport(),YES);
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.localShader.title") detail:WKLocalized(@"diag.localShader.detail") run:^(TKDiagnosticReport report) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ report(TKLocalShaderProbeReport(),YES); });
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.capturedShaders.title") detail:WKLocalized(@"diag.capturedShaders.detail") run:^(TKDiagnosticReport report) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ report(TKCapturedShaderProbeReport(),YES); });
        }],
    ]]];
#if TOLKARA_INTEGRATED_AUTH
    TKLocalAuthorization *authorization=self.localAuthorization;
    [sections addObject:[TKDiagnosticSection sectionWithTitle:WKLocalized(@"diag.local.title")
        footer:WKLocalized(@"diag.local.footer") items:@[
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.directAccess.title") detail:nil run:^(TKDiagnosticReport report) {
            [TKLocalAuthorization probeDirectAccess:^(NSString *result) { report(result,YES); }];
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.startRoute.title") detail:nil run:^(TKDiagnosticReport report) {
            [authorization startLocalRoute:^(NSString *result) { report(result,YES); }];
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.routeService.title") detail:nil run:^(TKDiagnosticReport report) {
            [TKLocalAuthorization probeLocalRouteService:^(NSString *result) {
                [result writeToFile:TKDocumentsPath(@"local-route-service-probe.txt") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                report(result,YES);
            }];
        }],
        [TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.stopRoute.title") detail:nil run:^(TKDiagnosticReport report) {
            [authorization stopLocalRoute];
            report(WKLocalized(@"diag.stopRoute.result"),YES);
        }],
    ]]];
#endif
    TKDiagnostic *(^endsSession)(TKDiagnostic *)=^(TKDiagnostic *diagnostic) { diagnostic.endsSession=YES; return diagnostic; };
    // Run from a timer callout, as at launch: these block the main thread.
    void (^onMainRunLoop)(dispatch_block_t)=^(dispatch_block_t block) {
        [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:NO block:^(NSTimer *timer) { (void)timer; block(); }];
    };
    NSArray<NSString *> *arguments=NSProcessInfo.processInfo.arguments;
    [sections addObject:[TKDiagnosticSection sectionWithTitle:WKLocalized(@"diag.session.title")
        footer:WKLocalized(@"diag.session.footer") items:@[
        endsSession([TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.rw.title") detail:WKLocalized(@"diag.sample.detail") run:^(TKDiagnosticReport report) {
            onMainRunLoop(^{ report(TKExecutionProbeReport(HP_WRITE_THEN_EXECUTE,arguments),YES); });
        }]),
        endsSession([TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.dual.title") detail:WKLocalized(@"diag.sample.detail") run:^(TKDiagnosticReport report) {
            onMainRunLoop(^{ report(TKExecutionProbeReport(HP_DUAL_MAPPING,arguments),YES); });
        }]),
        endsSession([TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.rwx.title") detail:WKLocalized(@"diag.sample.detail") run:^(TKDiagnosticReport report) {
            onMainRunLoop(^{ report(TKExecutionProbeReport(HP_READ_WRITE_EXECUTE,arguments),YES); });
        }]),
        endsSession([TKDiagnostic diagnosticWithTitle:WKLocalized(@"diag.shaderPause.title") detail:WKLocalized(@"diag.shaderPause.detail") run:^(TKDiagnosticReport report) {
            onMainRunLoop(^{ report(TKShaderPauseProbeReport(),YES); });
        }]),
    ]]];
    return sections;
}

#pragma mark Starting apps

#if TOLKARA_INTEGRATED_AUTH
// The developer service refuses rather than falling back, and a refusal the user
// cannot act on is the same as no message at all. The state is the helper's; the
// sentence is ours, so it is drawn in the app's language like every other one.
- (NSString *)authorizationBlockedText:(NSString *)state {
    if([state isEqualToString:WKAuthorizationBlockedNotEnrolled]) return WKLocalized(@"shell.auth.notEnrolled");
    if([state isEqualToString:WKAuthorizationBlockedUntrustedPeer]) return WKLocalized(@"shell.auth.untrustedPeer");
    if([state isEqualToString:WKAuthorizationBlockedDeveloperImage]) return WKLocalized(@"shell.auth.developerImage");
    if([state isEqualToString:WKAuthorizationBlockedServiceUnavailable]) return WKLocalized(@"shell.auth.serviceUnavailable");
    if([state isEqualToString:WKAuthorizationBlockedPreparationIncomplete]) return WKLocalized(@"shell.auth.preparation");
    return WKLocalized(@"shell.auth.generic");
}
// Enrolment is recorded here as the identifier the import verified. A device
// without one cannot be served by the helper at all, so say so before a route is
// started and a minute is spent timing out. Only the helper can say whether its
// protected store still holds the record; that is the state it reports later.
- (NSString *)preflightBlockedState {
    return WKAuthorizationPreflightState([NSUserDefaults.standardUserDefaults objectForKey:@"TKEnrolledDeviceIdentifier"]);
}
- (BOOL)refuseBeforeAuthorization:(NSString *)state {
    NSString *message=[self authorizationBlockedText:state];
    // The refusal is also in the log: a launch that stops before the status screen
    // exists must still leave a record of why.
    WKLog("host", @"developer service blocked before any route started: %@", state);
    if(self.navigation) [self alert:WKLocalized(@"shell.auth.title") message:message];
    else self.status.text=message;
    return YES;
}
// Developer service: the iPad's developer service prepares memory and detaches
// before any application code runs.
- (void)launchLocalApp:(TKApp *)app {
    if(self.sessionUsed) {
        [self alert:WKLocalized(@"shell.reopen.title") message:WKLocalized(@"shell.reopen.message")];
        return;
    }
    NSError *error=nil;
    if(!app || ![self.library executablePathForApp:app error:&error] || ![self.library workingDirectoryForApp:app error:&error]) {
        NSString *message=app ? error.localizedDescription : WKLocalized(@"shell.addAppFirst");
        if(self.navigation) [self alert:WKLocalized(@"shell.cannotStart.title") message:message];
        else self.status.text=message;
        return;
    }
    NSString *blocked=[self preflightBlockedState];
    if(blocked) { [self refuseBeforeAuthorization:blocked];return; }
    [self endSession:[NSString stringWithFormat:WKLocalized(@"shell.session.used"),app.name]];
    self.launchingApp=app;
    [self.library recordLaunchOfApp:app error:NULL];
    [self showStatusScreen];
    // Preserve responsiveness on an uncached shader while local translation
    // is being completed; a missing artifact must not become a nil library.
    setenv("TOLKARA_WAIT_FOR_MISSING_SHADERS","1",1);
    if([NSProcessInfo.processInfo.arguments containsObject:@"--local-shaders-only"])
        setenv("TOLKARA_LOCAL_SHADERS_ONLY","1",1);
    UIApplication.sharedApplication.idleTimerDisabled=YES;
    self.status.text=WKLocalized(@"shell.connecting");
    [self.launchProgress start];
    [self.localAuthorization startAndPrepareLocalAuthorization:^(NSString *report) {
        [report writeToFile:TKDocumentsPath(@"local-game-setup.txt") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        if(!self.localAuthorization.localSessionReady || !ng_use_local_authorization()) {
            NSString *blocked=self.localAuthorization.localSessionBlockedState;
            NSString *text=blocked ? [self authorizationBlockedText:blocked] : WKLocalized(@"shell.localLaunch.failed");
            self.status.text=[text stringByAppendingFormat:@"\n%@",report];
            [self showStartStopped];return;
        }
        self.status.text=WKLocalized(@"shell.loadingGame");
        // Guest main must enter from a timer callout, never a dispatch block.
        [self performSelector:@selector(startLocalGame) withObject:nil afterDelay:0];
    }];
}
- (void)startLocalGame { [self runNativeGame:YES app:self.launchingApp container:nil]; }
#endif
// Local signing: the page container holds the app's final code pages, signed
// with the user's own identity. Without it, say what is needed; the session
// stays usable and the library remains in front.
- (void)launchLocalSigningApp:(TKApp *)app {
    if(self.sessionUsed) {
        [self alert:WKLocalized(@"shell.reopen.title") message:WKLocalized(@"shell.reopen.message")];
        return;
    }
    NSError *error=nil;
    if(![self.library executablePathForApp:app error:&error] || ![self.library workingDirectoryForApp:app error:&error]) {
        [self alert:WKLocalized(@"shell.cannotStart.title") message:error.localizedDescription];
        return;
    }
    // The container is named after the executable's current SHA-256; hashing
    // it is slow, so look for the container off the main thread.
    if (self.wowController) [self.wowController beginStartup];
    self.libraryController.navigationItem.prompt=WKLocalizedFormat(@"shell.preparingApp",app.name);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSString *sha=[self.library currentSHA256OfApp:app error:NULL];
        NSString *container=TKLocalSigningFindContainer(NSHomeDirectory(),sha);
        dispatch_async(dispatch_get_main_queue(),^{
            self.libraryController.navigationItem.prompt=nil;
            if(self.sessionUsed) {
                [self alert:WKLocalized(@"shell.reopen.title") message:WKLocalized(@"shell.reopen.message")];
                return;
            }
            if(!container) {
                PrepareLocalSigningFolder();
                [self.wowController finishStartupWithMessage:LocalSigningNeeds(sha?:app.sha256) failed:YES];
                [self alert:WKLocalized(@"shell.containerNeeded.title") message:LocalSigningNeeds(sha?:app.sha256)];
                return;
            }
            [self endSession:[NSString stringWithFormat:WKLocalized(@"shell.session.used"),app.name]];
            self.launchingApp=app;
            [self.library recordLaunchOfApp:app error:NULL];
            [self showStatusScreen];
            // As for Developer service: an uncached shader waits instead of failing.
            setenv("TOLKARA_WAIT_FOR_MISSING_SHADERS","1",1);
            UIApplication.sharedApplication.idleTimerDisabled=YES;
            self.status.text=WKLocalized(@"shell.loadingGame");
            // Guest main must enter from a timer callout, never a dispatch block.
            [self performSelector:@selector(startSignedGame:) withObject:container afterDelay:0];
        });
    });
}
- (void)startSignedGame:(NSString *)container { [self runNativeGame:YES app:self.launchingApp container:container]; }
// External JIT: a tool outside the app prepares memory.
- (void)launchExternalJITApp:(TKApp *)app {
    if(self.sessionUsed) {
        [self alert:WKLocalized(@"shell.reopen.title") message:WKLocalized(@"shell.reopen.message")];
        return;
    }
    NSError *error=nil;
    if(![self.library executablePathForApp:app error:&error] || ![self.library workingDirectoryForApp:app error:&error]) {
        [self alert:WKLocalized(@"shell.cannotStart.title") message:error.localizedDescription];
        return;
    }
    // Never enter the guest while the debugger exchange is still pending.
    if(self.externalJITReservationInProgress || !ng_arena_reserved()) {
        [self reserveExecutableMemory];
        [self alert:WKLocalized(@"shell.jit.title") message:WKLocalized(@"shell.jit.message")];
        return;
    }
    [self endSession:[NSString stringWithFormat:WKLocalized(@"shell.session.used"),app.name]];
    self.launchingApp=app;
    [self.library recordLaunchOfApp:app error:NULL];
    [self showStatusScreen];
    // An uncached shader waits instead of failing.
    setenv("TOLKARA_WAIT_FOR_MISSING_SHADERS","1",1);
    UIApplication.sharedApplication.idleTimerDisabled=YES;
    self.status.text=WKLocalized(@"shell.loadingGame");
    // Enter from a timer callout, never a dispatch block.
    [self performSelector:@selector(startExternalJITGame) withObject:nil afterDelay:0];
}
- (void)startExternalJITGame {
    WKExternalJITDiagnosticsBegin(self.executionModeSource);
    WKExternalJITDiagnosticsCheckpoint(@"external-route-selected");
    WKExternalJITDiagnosticsMemory(@"route-selected");
    (void)ng_use_external_authorization();
    [self runNativeGame:YES app:self.launchingApp container:nil];
}

#pragma mark Native runs

// Refuse a native startup before it begins; the runtime log says why.
- (void)refuseNativeGame:(NSString *)reason {
    WKGuestLogKeepPrevious(TKDocumentsPath(@"native-guest.log"), TKDocumentsPath(@"native-guest.previous.log"), NULL);
    FILE *log=fopen(TKDocumentsPath(@"native-guest.log").fileSystemRepresentation,"w");
    if (log) { fprintf(log,"[host] native startup refused: %s\n",reason.UTF8String); fclose(log); }
    self.status.text=reason;
}
// Only an unusable --execution-mode stops a diagnostic launch. An invalid
// TOLKARA_MODE preselection just means no mode: the launch flags decide.
- (BOOL)refuseInvalidModeArgument {
    if (![self.executionModeSource hasPrefix:TKExecutionModeSourceInvalidArgument]) return NO;
    [self refuseNativeGame:[NSString stringWithFormat:@"Cannot start: %@.",self.executionModeSource]];
    return YES;
}
// A launch flag that decides the mode by itself. It replaces a saved choice or
// a preselection (the log keeps what it replaced), but a --execution-mode that
// says otherwise is refused: two explicit flags that disagree are not settled.
- (BOOL)forceExecutionMode:(TKExecutionMode)mode by:(NSString *)flag {
    NSString *source=self.executionModeSource;
    if (self.executionMode!=mode && [source isEqualToString:TKExecutionModeSourceArgument]) {
        [self refuseNativeGame:[NSString stringWithFormat:@"--execution-mode=%s conflicts with %@, which uses %@. Pass only one of them.",
            ModeIdentifier(self.executionMode),flag,TKExecutionModeName(mode)]];
        return NO;
    }
    self.executionModeSource=self.executionMode!=mode && ![source isEqualToString:TKExecutionModeSourceNone] ?
        [NSString stringWithFormat:@"%@ (overrides %s from %@)",flag,ModeIdentifier(self.executionMode),source] : flag;
    self.executionMode=mode;
    fprintf(stderr,"[host] execution mode=%s source=%s\n",ModeIdentifier(mode),self.executionModeSource.UTF8String);
    return YES;
}
// --native-initializer / --native-startup: the container from --signed-image=
// if given, else Local signing's container for the selected app when that is
// the mode, else the Developer-service/debugger path exactly as before modes
// existed.
- (void)startNativeDiagnostic:(BOOL)fullStartup {
    if ([self refuseInvalidModeArgument]) return;
    NSString *problem=nil, *container=TKSignedImagePath(NSProcessInfo.processInfo.arguments,NSHomeDirectory(),&problem);
    if (problem) { [self refuseNativeGame:[NSString stringWithFormat:@"--signed-image rejected: %@.",problem]];return; }
    if (container) { if (![self forceExecutionMode:TKExecutionModeLocalSigning by:@"--signed-image"]) return; }
    TKApp *app=[self appFromArguments];
    if (!container && self.executionMode==TKExecutionModeLocalSigning) {
        NSString *sha=app ? [self.library currentSHA256OfApp:app error:NULL]: nil;
        container=TKLocalSigningFindContainer(NSHomeDirectory(),sha);
        if (!container) {
            PrepareLocalSigningFolder();
            // A saved choice or preselection is shared with the interactive app; say how to override it.
            NSString *reason=LocalSigningNeeds(sha?:app.sha256);
            if (![self.executionModeSource isEqualToString:TKExecutionModeSourceArgument])
                reason=[reason stringByAppendingFormat:@" (Local signing is the %@ execution mode; pass --execution-mode=developer-service for the debugger path.)",
                    [self.executionModeSource isEqualToString:TKExecutionModeSourceSaved]?@"saved":@"preselected"];
            [self refuseNativeGame:reason];return;
        }
    }
    // External JIT names its route; nothing infers it. A build without it
    // refuses rather than taking another route under that name.
    if (!container && self.executionMode==TKExecutionModeExternalJIT) {
        WKExternalJITDiagnosticsBegin(self.executionModeSource);
        WKExternalJITDiagnosticsCheckpoint(@"external-route-selected");
        WKExternalJITDiagnosticsMemory(@"route-selected");
        NSString *unavailable=nil;
        if (!TKExecutionModeAvailable(TKExecutionModeExternalJIT,&unavailable) || !ng_use_external_authorization()) {
            [self refuseNativeGame:unavailable?:@"External JIT could not be selected for this run."];return;
        }
    }
#if TOLKARA_INTEGRATED_AUTH
    // Opt-in: without it these runs wait for a Mac-side debugger as before.
    if (!container && app && [NSProcessInfo.processInfo.arguments containsObject:@"--local-native-authorization"]) {
        [self prepareNativeDiagnostic:fullStartup app:app];return;
    }
#endif
    [self runNativeGame:fullStartup app:app container:container];
}
#if TOLKARA_INTEGRATED_AUTH
// --local-native-authorization: this iPad's Developer service prepares memory,
// as for a library launch (launchLocalApp). It must be ready and selected
// before ng_initialize, which reads the same argument; the service detaches
// before any application code runs.
- (void)prepareNativeDiagnostic:(BOOL)fullStartup app:(TKApp *)app {
    self.launchingApp=app;
    self.nativeFullStartup=fullStartup;
    NSString *blocked=[self preflightBlockedState];
    if(blocked) { [self refuseBeforeAuthorization:blocked];return; }
    self.status.text=[NSString stringWithFormat:@"Preparing %@\nConnecting to the developer service…",app.name ?: @"app"];
    [self.launchProgress start];
    [self.localAuthorization startAndPrepareLocalAuthorization:^(NSString *report) {
        [report writeToFile:TKDocumentsPath(@"local-game-setup.txt") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        if(!self.localAuthorization.localSessionReady || !ng_use_local_authorization()) {
            NSString *blocked=self.localAuthorization.localSessionBlockedState;
            NSString *text=blocked ? [self authorizationBlockedText:blocked] : WKLocalized(@"shell.auth.generic");
            [self refuseNativeGame:text];
            self.status.text=[text stringByAppendingFormat:@"\n%@",report];
            [self showStartStopped];return;
        }
        // Guest main must enter from a timer callout, never a dispatch block.
        [self performSelector:@selector(startPreparedNativeDiagnostic) withObject:nil afterDelay:0];
    }];
}
- (void)startPreparedNativeDiagnostic { [self runNativeGame:self.nativeFullStartup app:self.launchingApp container:nil]; }
- (void)localServiceWaiting:(NSNotification *)notification {
    if(notification.object!=self.localAuthorization)return;
    self.waitedForLocalService=YES;
    self.status.text=WKLocalized(@"shell.waitingForLocal");
    [self.status.superview layoutIfNeeded];
}
- (void)arenaWillPrepare:(NSNotification *)notification {
    double mib = [notification.userInfo[@"bytes"] unsignedLongLongValue] / (1024.0 * 1024.0);
    self.status.text=self.wowController?WKLocalized(@"shell.preparingToRun"):
        WKLocalizedFormat(@"shell.settingUpMemory",mib);
    if(self.waitedForLocalService) self.status.text=[self.status.text stringByAppendingString:
        WKLocalized(@"shell.mobileData.off")];
    [self.launchProgress start];
    [self.status.superview layoutIfNeeded];
}
- (void)arenaDidPrepare:(NSNotification *)notification {
    if ([notification.userInfo[@"prepared"] boolValue] && self.launchingApp)
        self.status.text=WKLocalized(@"shell.preparationComplete");
    else [self.launchProgress stop];
    if(self.waitedForLocalService) self.status.text=[self.status.text stringByAppendingString:
        WKLocalized(@"shell.mobileData.on")];
    [self.status.superview layoutIfNeeded];
}
#endif
// What startup is doing, below the elapsed time, until the app's own window
// is on screen: application code may hold the main thread meanwhile.
- (void)startStartupActivityInFolder:(NSString *)folder {
    static mach_timebase_info_data_t timebase;
    if (!timebase.denom) mach_timebase_info(&timebase);
    [self.startupActivity startInFolder:folder step:^NSString *(NSTimeInterval *seconds) {
        NGStartupStep now=ng_startup_step();
        if (now.step) *seconds=(double)(mach_absolute_time()-now.since)*timebase.numer/timebase.denom/1e9;
        return TKStartupStepText(now.step,now.done,now.total);
    }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowBecameVisible:)
                                               name:UIWindowDidBecomeVisibleNotification object:nil];
}
- (void)windowBecameVisible:(NSNotification *)notification {
    UIWindow *window=notification.object;
    if (window!=self.window && window.windowLevel==UIWindowLevelNormal) {
        [self stopStartupActivity];
        // The guest's own window is on screen: this is the moment loading ends
        // and the game is running.
        if (self.launchingApp && self.wowController) [self.wowController guestDidStartRunning];
    }
}
- (void)stopStartupActivity {
    [self.startupActivity stop];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIWindowDidBecomeVisibleNotification object:nil];
}
// container: Local signing's validated page container, or nil for the
// Developer-service/debugger path. Callers choose it; this only applies it.
// Bound the host's final notification, preferences sync and stdio flush. The
// runtime's exit() route can run guest destructors, which is not safe for this
// screen; retain the product's _exit path once its own cleanup has run.
static void EndClosingProcess(void) __attribute__((noreturn));
static void EndClosingProcess(void) {
    pe_deadline(0, 3);
    WKEndProcess(0);
}

// The page a session ends on, and the countdown before WolkaraForever takes itself away.
//
// One guest per process, so after the game ends this process can never start another; the
// next tap on WolkaraForever is what makes Play work again. Saying that on the screen, over whatever
// the guest left behind, with the mark and the number falling, is the whole point: the app
// leaves by itself and the user is told what to do rather than left on a launcher whose Play
// does nothing.
// Every way out of this page uses bounded host cleanup, never exit(): after a game has run,
// exit() runs the game's static destructors while its threads are alive, and one of them aborts.
- (void)showClosingPage:(NSString *)reason {
    static UIWindow *closing;
    if (closing) return;
    UIWindowScene *scene = self.window.windowScene;
    if (!scene) {
        for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes)
            if ([candidate isKindOfClass:UIWindowScene.class]) { scene=(UIWindowScene *)candidate; break; }
    }
    if (!scene) { EndClosingProcess(); }
    closing = [[UIWindow alloc] initWithWindowScene:scene];
    closing.windowLevel = UIWindowLevelAlert + 1;
    UIView *root = [UIView new];
    root.backgroundColor = [UIColor colorWithRed:0.025 green:0.045 blue:0.075 alpha:1];
    closing.rootViewController = [UIViewController new];
    closing.rootViewController.view.backgroundColor = root.backgroundColor;
    BOOL compactClosing = self.window.bounds.size.height < 600;

    UIImage *mark = [UIImage imageNamed:@"WolkaraForeverLogo"];
    UIImageView *logo = [[UIImageView alloc] initWithImage:mark];
    logo.contentMode = UIViewContentModeScaleAspectFit;
    logo.accessibilityLabel = @"WolkaraForever";
    logo.accessibilityIdentifier = @"wolkaraforever.closing.mark";

    UILabel *title = [UILabel new];
    title.text = reason;
    title.numberOfLines = 0;
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:compactClosing ? 20 : 28 weight:UIFontWeightBold];

    UILabel *instructions = [UILabel new];
    instructions.text = WKLocalized(@"shell.closing.instructions");
    instructions.numberOfLines = 0;
    instructions.textAlignment = NSTextAlignmentCenter;
    instructions.textColor = [UIColor colorWithRed:0.66 green:0.72 blue:0.78 alpha:1];
    instructions.font = [UIFont systemFontOfSize:compactClosing ? 15 : 17 weight:UIFontWeightRegular];

    UILabel *countdown = [UILabel new];
    countdown.text = @"5";
    countdown.textAlignment = NSTextAlignmentCenter;
    countdown.textColor = [UIColor colorWithRed:0.88 green:0.73 blue:0.43 alpha:1];
    countdown.font = [UIFont systemFontOfSize:compactClosing ? 64 : 96 weight:UIFontWeightThin];
    countdown.accessibilityIdentifier = @"wolkaraforever.closing.countdown";

    // The countdown is the way out; this is the way out when the countdown cannot
    // happen. A page that only leaves by itself leaves the user with nothing to
    // press if it does not, which is exactly the dead end it exists to prevent.
    UIButton *closeNow = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *closeConfiguration = UIButtonConfiguration.filledButtonConfiguration;
    closeConfiguration.title = WKLocalized(@"home.action.close");
    closeConfiguration.baseBackgroundColor = [UIColor colorWithRed:0.88 green:0.73 blue:0.43 alpha:1];
    closeConfiguration.baseForegroundColor = [UIColor colorWithRed:0.08 green:0.065 blue:0.035 alpha:1];
    closeConfiguration.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    closeConfiguration.contentInsets = NSDirectionalEdgeInsetsMake(14, 18, 14, 18);
    closeNow.configuration = closeConfiguration;
    closeNow.accessibilityIdentifier = @"wolkaraforever.closing.close";
    [closeNow addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        (void)action;
        WKLog("host", @"closing now: the user pressed Close WolkaraForever");
        EndClosingProcess();
    }] forControlEvents:UIControlEventTouchUpInside];

    // A landscape phone cannot fit the tall iPad column. Keep the mark/countdown
    // beside the text and action, leaving Close reachable even with large text.
    UIStackView *column;
    if (compactClosing) {
        UIStackView *symbol = [[UIStackView alloc] initWithArrangedSubviews:@[logo, countdown]];
        symbol.axis = UILayoutConstraintAxisVertical;
        symbol.alignment = UIStackViewAlignmentCenter;
        symbol.spacing = 8;
        [symbol.widthAnchor constraintEqualToConstant:96].active = YES;
        UIStackView *details = [[UIStackView alloc] initWithArrangedSubviews:@[title, instructions, closeNow]];
        details.axis = UILayoutConstraintAxisVertical;
        details.alignment = UIStackViewAlignmentFill;
        details.spacing = 12;
        column = [[UIStackView alloc] initWithArrangedSubviews:@[symbol, details]];
        column.axis = UILayoutConstraintAxisHorizontal;
    } else {
        column = [[UIStackView alloc] initWithArrangedSubviews:@[logo, title, instructions, countdown, closeNow]];
        column.axis = UILayoutConstraintAxisVertical;
    }
    column.alignment = UIStackViewAlignmentCenter;
    column.spacing = 24;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    [closing.rootViewController.view addSubview:column];
    NSLayoutConstraint *logoHeight = [logo.heightAnchor constraintEqualToConstant:compactClosing ? 64 : 120];
    logoHeight.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [column.centerYAnchor constraintEqualToAnchor:closing.rootViewController.view.centerYAnchor],
        [column.topAnchor constraintGreaterThanOrEqualToAnchor:closing.rootViewController.view.safeAreaLayoutGuide.topAnchor constant:16],
        [column.bottomAnchor constraintLessThanOrEqualToAnchor:closing.rootViewController.view.safeAreaLayoutGuide.bottomAnchor constant:-16],
        [column.leadingAnchor constraintGreaterThanOrEqualToAnchor:closing.rootViewController.view.safeAreaLayoutGuide.leadingAnchor constant:32],
        [column.trailingAnchor constraintLessThanOrEqualToAnchor:closing.rootViewController.view.safeAreaLayoutGuide.trailingAnchor constant:-32],
        [column.widthAnchor constraintLessThanOrEqualToConstant:compactClosing ? 760 : 560],
        compactClosing ? [logo.widthAnchor constraintEqualToConstant:88] : [logo.widthAnchor constraintEqualToAnchor:column.widthAnchor],
        logoHeight,
        [closeNow.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    if (!compactClosing) [instructions.widthAnchor constraintEqualToAnchor:column.widthAnchor].active = YES;
    [closing makeKeyAndVisible];
    WKLog("host", @"%@; closing in 5", reason);

    __block NSInteger remaining = 5;
    NSTimer *ticker = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        remaining--;
        countdown.text = [NSString stringWithFormat:@"%ld", (long)MAX(remaining, 0)];
        WKLog("host", @"closing in %ld", (long)MAX(remaining, 0));
        if (remaining <= 0) { [timer invalidate]; EndClosingProcess(); }
    }];
    [NSRunLoop.mainRunLoop addTimer:ticker forMode:NSRunLoopCommonModes];
}
// A library launch that never got as far as running the guest cannot be retried in this
// process either: Play is inert once a session has been used. Say why in the log and put the
// closing page up, so the next tap on WolkaraForever is a fresh launch with the game startable again.
- (void)endSessionThatCannotStartAgain:(NSString *)why log:(FILE *)log {
    if (!self.uiSession) return;
    fprintf(log, "[host] %s; ending this process so the next launch can start the game\n", why.UTF8String);
    fflush(log);
    [self showClosingPage:WKLocalized(@"shell.didNotStart")];
}
- (void)runNativeGame:(BOOL)fullStartup app:(TKApp *)app container:(NSString *)container {
    NSArray<NSString *> *arguments=NSProcessInfo.processInfo.arguments;
    BOOL externalJIT = !container && self.executionMode==TKExecutionModeExternalJIT;
    if (externalJIT && (self.externalJITReservationInProgress || !ng_arena_reserved())) {
        [self refuseNativeGame:WKLocalized(@"shell.jit.message")];
        [self showStartStopped];
        return;
    }
    WKHostLifetimeDiagnosticsBegin(self.executionModeSource);
    WKHostLifetimeDiagnosticsCheckpoint(@"native-startup-entered");
    WKHostLifetimeDiagnosticsMemory(@"native-startup-entered");
    if (externalJIT) {
        WKExternalJITDiagnosticsCheckpoint(@"native-startup-entered");
        WKExternalJITDiagnosticsMemory(@"native-startup-entered");
    }
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    NSString *logPath = TKDocumentsPath(@"native-guest.log");
    // The previous session's log is kept beside the new one, so a crash or a freeze can still be read
    // after the next start: one generation, moved (never copied) before the new log is opened.
    NSString *rotationProblem = nil;
    WKGuestLogKeep kept = WKGuestLogKeepPrevious(logPath, TKDocumentsPath(@"native-guest.previous.log"), &rotationProblem);
    FILE *log = fopen(logPath.fileSystemRepresentation, "w");
    if (!log) { self.status.text = WKLocalized(@"shell.logUnavailable"); [self showStartStopped]; return; }
    if (kept == WKGuestLogKeepMoved) fprintf(log, "[host] previous session's log: moved to native-guest.previous.log\n");
    else if (kept == WKGuestLogKeepNothing) fprintf(log, "[host] previous session's log: none\n");
    else fprintf(log, "[host] previous session's log: not kept (%s)\n", rotationProblem.UTF8String ?: "unknown error");
    setvbuf(log, NULL, _IOLBF, 0);
    dup2(fileno(log), STDERR_FILENO);
    dup2(fileno(log), STDOUT_FILENO);
    setvbuf(stdout, NULL, _IOLBF, 0);
    for (NSString *argument in arguments) if ([argument hasPrefix:@"--probe-run-id="]) fprintf(log,"%s\n",argument.UTF8String);
    fprintf(log,"[host] execution mode=%s source=%s\n",ModeIdentifier(self.executionMode),self.executionModeSource.UTF8String);
    // The controller inspector starts before this log exists, and AKLog writes
    // to stderr, so its first report went nowhere. Report again now that the
    // log is attached: this is the inventory, and everything pressed follows it.
    [AKControllerInspector.shared logInventories];
    NSString *map = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Guest/libraries.json"];
    NSError *error=nil;
    NSString *path=app ? [self.library executablePathForApp:app error:&error] : nil;
    // The application finds its resources relative to its working directory.
    NSString *directory=path ? [self.library workingDirectoryForApp:app error:&error] : nil;
    if (!directory) {
        self.status.text=app ? error.localizedDescription : WKLocalized(@"shell.importFirst");
        fprintf(log,"[host] %s\n",self.status.text.UTF8String);
        [self showStartStopped];
        [self endSessionThatCannotStartAgain:self.status.text log:log];
        return;
    }
    fprintf(log,"[host] app=%s sha256=%s\n",app.name.UTF8String,app.sha256.UTF8String);
    [self startStartupActivityInFolder:directory];
    if (chdir(directory.fileSystemRepresentation)) fprintf(log,"[host] app working directory failed: %s\n",strerror(errno));
    else fprintf(log,"[host] app working directory=%s\n",directory.fileSystemRepresentation);
    // The game is told the shorter of two names for that same folder; everything the host itself
    // reads keeps the plain one. See ShortGamePath.h.
    NSString *note=nil, *presented=TKShortGameDirectory(directory,&note);
    fprintf(log,"[host] game folder path is %lu long: %s\n",(unsigned long)directory.length,note.UTF8String ?: "-");
    if (![presented isEqual:directory] && [path hasPrefix:[directory stringByAppendingString:@"/"]]) {
        path=[presented stringByAppendingString:[path substringFromIndex:directory.length]];
        TKPresentGameDirectory(presented);
        fprintf(log,"[host] presented to the game as %s\n",presented.fileSystemRepresentation);
    }
    // iPad touch only: TouchPlay's button list, read once for this game from the game folder (the
    // working directory just entered). Without it the game still plays, with plain 1.0.8 taps, and
    // the player is told once how to get the buttons. The guest's own copy of the reader reads the
    // same file from the working directory; nothing else here depends on the result.
    if (AKInterfaceModeIsTouchPlay()) {
        AKTouchContract *touchContract=AKTouchContractLoadForGame([NSURL fileURLWithPath:directory isDirectory:YES],^(NSString *key){
            self.status.text=WKLocalized(@"touch.contract.missing");
            fprintf(log,"[host] touch contract: none usable in %s; plain taps (%s)\n",directory.fileSystemRepresentation,key.UTF8String);
        });
        if (touchContract) fprintf(log,"[host] touch contract: %lu areas, hold %.2f s, %s-handed\n",(unsigned long)touchContract.areas.count,touchContract.holdSeconds,touchContract.leftHanded?"left":"right");
    }
    // A profile's caseAliases: folders the application names in another case
    // than its installer wrote them, which only macOS's file system ignores.
    for (NSString *line in [self.library linkCaseAliasesForApp:app]) fprintf(log,"[host] %s\n",line.UTF8String);
    // A CASC install's index set can be left truncated by the client's own
    // interrupted index commit, which then refuses to bind that mapping table and
    // aborts the launch. Repair the generations before the guest runs; only index
    // files in a directory shaped like Data/data are touched, so an application
    // without a CASC store is unaffected.
    NSString *cascDataDir=[directory.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Data/data"];
    for (NSString *line in TKWoWCASCRepairIndexGenerations(cascDataDir)) fprintf(log,"[host] %s\n",line.UTF8String);
    // A profile's command line for a compatibility runtime (data from the
    // profile; nothing here changes the application). `${Documents}` in a
    // variable's value stands for the absolute Documents folder.
    NSString *documents=TKDocumentsPath(@"");
    NSMutableDictionary<NSString *, NSString *> *environment=[app.environment mutableCopy];
    for (NSString *argument in arguments) if ([argument hasPrefix:@"--guest-environment="]) {
        // Development launches may set a variable over the profile's (NAME=value).
        NSString *setting=[argument substringFromIndex:20];
        NSUInteger equals=[setting rangeOfString:@"="].location;
        if (equals!=NSNotFound && equals>0) environment[[setting substringToIndex:equals]]=[setting substringFromIndex:equals+1];
    }
    for (NSString *name in [environment.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *value=[environment[name] stringByReplacingOccurrencesOfString:@"${Documents}" withString:documents];
        setenv(name.UTF8String,value.UTF8String,1);
        fprintf(log,"[host] environment %s=%s\n",name.UTF8String,TKHomeDisplayPath(value,NSHomeDirectory()).UTF8String);
    }
    NSMutableArray<NSString *> *launchArguments=[app.arguments mutableCopy];
    BOOL guestArgumentsOverridden=NO;
    for (NSString *argument in arguments) if ([argument hasPrefix:@"--guest-arguments="]) {
        // Development launches may replace the profile's arguments (tab-separated).
        [launchArguments setArray:[[argument substringFromIndex:18] componentsSeparatedByString:@"\t"]];
        guestArgumentsOverridden=YES;
    }
    // An experimental browser result is held only until this exact launch point.
    // Development argument overrides never receive it.
    if (guestArgumentsOverridden) [TKBattleNetSession clear];
    else [launchArguments addObjectsFromArray:[TKBattleNetSession handOffForProfile:app.profile]];
    const char *argv[64]; size_t argc=0;
    for (NSString *argument in launchArguments) if (argc<64) { argv[argc++]=argument.UTF8String; fprintf(log,"[host] argument %s\n",argument.UTF8String); }
    ng_set_arguments(argv,argc);
    // A profile's runtime libraries (opened by path, not linked) are placed with it.
    if (app.runtime) {
        NSString *runtime=TKDocumentsPath(app.runtime);
        NSMutableArray<NSString *> *paths=[NSMutableArray new];
        const char *libraries[64]; size_t count=0;
        for (NSString *library in app.libraries) if (count<64) {
            [paths addObject:[runtime stringByAppendingPathComponent:library]];
            libraries[count++]=paths.lastObject.fileSystemRepresentation;
            fprintf(log,"[host] library %s\n",library.UTF8String);
        }
        ng_set_libraries(runtime.fileSystemRepresentation,libraries,count);
        if (app.codePool) {
            ng_set_code_pool((size_t)app.codePool<<20);
            fprintf(log,"[host] code pool %lu MB\n",(unsigned long)app.codePool);
        }
    }
    // Local signing: the runtime validates the container against this
    // executable and refuses it after Developer service was selected.
    if (container) {
        NSString *shown=TKHomeDisplayPath(container,NSHomeDirectory());
        char reason[256]={0};
        if(!ng_use_signed_image(container.fileSystemRepresentation,reason,sizeof reason)) {
            fprintf(log,"[host] signed-image rejected: %s (container=%s)\n",reason[0]?reason:"backend unavailable",shown.UTF8String); fflush(log);
            [TKBattleNetSession gameEnded];
            // One startup attempt per process, as for Developer service.
            NSString *retry=WKLocalized(@"shell.retry.reopen");
            if(self.sessionUsed) retry=WKLocalized(@"shell.retry.reopenOrMode");
            self.status.text=WKLocalizedFormat(@"shell.localSigning.failed",reason[0]?reason:"see runtime log",retry);
            [self showStartStopped];
            [self endSessionThatCannotStartAgain:self.status.text log:log];
            return;
        }
        fprintf(log,"[host] signed-image container=%s\n",shown.UTF8String); fflush(log);
    }
    // A recovery marker belongs to this launch only. Clear an interrupted prior
    // launch before entering native code, then consume the marker it produces.
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WolkaraForever.GuestFailure.DamagedInstallation"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WolkaraForever.GuestAlert.Last"];
    // Network health is explicitly armed from Game Settings Manager for this one launch. Consume
    // it before guest entry so an interrupted launch cannot leave diagnostics on next time.
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    BOOL networkHealth=[defaults boolForKey:@"WolkaraForever.NetworkHealth.NextLaunch"];
    [defaults removeObjectForKey:@"WolkaraForever.NetworkHealth.NextLaunch"];
    ng_set_network_health(networkHealth);
    if(networkHealth) fprintf(log,"[host] network health: anonymous TCP counters enabled for this launch\n");
    AKTouchCrashGuardBeginSession();
    ng_set_exit_observer(GuestExitObserver, NULL);
    BOOL ok = ng_initialize(path.fileSystemRepresentation, NSBundle.mainBundle.privateFrameworksPath.fileSystemRepresentation, map.fileSystemRepresentation, log, fullStartup);
    int guestCode=0;
    BOOL guestClosed=fullStartup && ng_main_returned(&guestCode);
    if (ok || guestClosed) AKTouchCrashGuardEndSession(); else AKTouchCrashGuardAbandonSession();
    [TKBattleNetSession gameEnded];
    WKHostLifetimeDiagnosticsMemory(@"native-return");
    WKHostLifetimeDiagnosticsFinish(ok);
    if (externalJIT) {
        WKExternalJITDiagnosticsMemory(@"native-return");
        WKExternalJITDiagnosticsFinish(ok, guestClosed, guestCode);
    }
    NSString *guestDamage=[NSUserDefaults.standardUserDefaults stringForKey:@"WolkaraForever.GuestFailure.DamagedInstallation"];
    NSString *guestAlert=[NSUserDefaults.standardUserDefaults stringForKey:@"WolkaraForever.GuestAlert.Last"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WolkaraForever.GuestFailure.DamagedInstallation"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WolkaraForever.GuestAlert.Last"];
    if(fullStartup && guestDamage.length) {
        fprintf(log,"[host] guest reported damaged installation; offering launcher repair\n"); fflush(log);
        WKLog(@"wow", @"guest-error class=damaged-installation message=%@",guestDamage);
        self.status.text=WKLocalized(@"shell.repairRequired.status");
        [self showStartStopped];
        [self presentDamagedInstallationRecovery:guestDamage];
        return;
    }
    if(fullStartup && guestAlert.length) {
        WKLog(@"wow", @"guest-error class=guest-alert message=%@",guestAlert);
    }
    // The outcome as the host saw it (tools/run.sh requires "returned").
    fprintf(log,"[host] native %s %s\n",fullStartup?"startup":"first initializer",ok?"returned":"stopped"); fflush(log);
    if (guestClosed) fprintf(log,"[host] guest main returned code %d\n",guestCode);
    self.status.text = guestClosed ? [app.name stringByAppendingString:WKLocalized(@"shell.closed")] :
                       ok ? WKLocalized(@"shell.firstInitializer") : WKLocalized(@"shell.nativeStopped");
    [self showStartStopped];
    if (guestClosed) [self.wowController finishStartupWithMessage:WKLocalized(@"shell.sessionEnded") failed:NO];
    // Whether the game returned or never entered, one full attempt consumes this
    // process. A nonzero main return is still a game exit, not a failure to enter.
    if (fullStartup)
        [self endSession:guestClosed?WKLocalized(@"shell.session.gameClosed"):
            WKLocalized(@"shell.session.didNotStart")];
    if (fullStartup && self.uiSession) {
        fprintf(log,"[host] %s: the session is over; ending this process so the next launch can start the game\n",
                guestClosed ? "guest closed" : "the guest did not start");
        fflush(log);
        [self showClosingPage:guestClosed ? [app.name stringByAppendingString:WKLocalized(@"shell.hasClosed")]
                                         : WKLocalized(@"shell.didNotStart")];
    }
    // Runtime callbacks retain this log for the life of the guest.
}

#pragma mark Development runs (launch arguments)

- (void)startGuest {
    if (self.externalJITReservationInProgress) {
        self.startGuestAfterJITReservation=YES;
        return;
    }
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    if([arguments containsObject:@"--local-shader-probe"]) {
        self.status.text=@"Testing the local shader compiler…";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSString *report=TKLocalShaderProbeReport();
            dispatch_async(dispatch_get_main_queue(),^{self.status.text=report;});
        });
        return;
    }
    if([arguments containsObject:@"--captured-shader-probe"]) {
        self.status.text=@"Compiling the captured shader libraries on this iPad…";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSString *report=TKCapturedShaderProbeReport();
            dispatch_async(dispatch_get_main_queue(),^{self.status.text=report;});
        });
        return;
    }
    // Tolkara Management (the Mac app) removes an application's files from
    // Documents; the result goes to Documents/management-result.txt.
    NSUInteger removal=[arguments indexOfObject:@"--remove-app-folder"];
    if(removal!=NSNotFound) {
        NSString *result=@"Not removed: --remove-app-folder needs a folder.";
        if(removal+1<arguments.count) {
            NSError *error=nil;
            NSArray<NSString *> *names=[self.library removeApplicationFolder:arguments[removal+1] error:&error];
            result=names ? [NSString stringWithFormat:@"Removed %@ (%@).",arguments[removal+1],[names componentsJoinedByString:@", "]]
                : [@"Not removed: " stringByAppendingString:error.localizedDescription];
        }
        self.status.text=result;
        [result writeToFile:TKDocumentsPath(@"management-result.txt") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
#if TOLKARA_INTEGRATED_AUTH
    if([arguments containsObject:@"--prepare-authorization-import"]) {
        self.status.text=[TKEnrollmentImport prepare]?@"Protected enrollment handoff directory ready.":@"Enrollment handoff directory unavailable.";
        return;
    }
    if([arguments containsObject:@"--import-authorization-enrollment"]) {
        NSUInteger device=[arguments indexOfObject:@"--expected-device"];
        NSUInteger fingerprint=[arguments indexOfObject:@"--expected-enrollment-fingerprint"];
        NSString *result=@"Enrollment import arguments missing.";
        if(device!=NSNotFound && device+1<arguments.count && fingerprint!=NSNotFound && fingerprint+1<arguments.count)
            result=[TKEnrollmentImport importPendingWithDevice:arguments[device+1] fingerprint:arguments[fingerprint+1]];
        self.status.text=result;
        [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/authorization-import-result.txt"]
            atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    if([arguments containsObject:@"--native-retry-probe"]) {
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/native-retry-probe.txt"];
        FILE *log=fopen(path.fileSystemRepresentation,"w");
        if(!log) { self.status.text=@"Cannot open retry probe log.";return; }
        NSString *absent=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        BOOL first=ng_initialize(absent.fileSystemRepresentation,"","",log,false);
        BOOL second=ng_initialize(absent.fileSystemRepresentation,"","",log,false);
        BOOL passed=!first && !second && [NSProcessInfo.processInfo.arguments containsObject:@"--native-retry-probe"];
        fprintf(log,"Native retry guard %s; no guest executable loaded or run.\n",passed?"PASS":"FAIL");
        fclose(log);self.status.text=passed?@"Native retry guard passed; no game code executed.":@"Native retry guard failed.";
        return;
    }
    if([arguments containsObject:@"--local-connected-arena-probe"] || [arguments containsObject:@"--local-execution-probe"]) {
        BOOL executeProbe=[arguments containsObject:@"--local-execution-probe"];

        self.status.text=@"Preparing the authenticated local debugger…";
        [self.localAuthorization startAndPrepareLocalAuthorization:^(NSString *setup) {
            NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:executeProbe?@"Documents/local-execution-probe.txt":@"Documents/local-connected-arena-probe.txt"];
            [setup writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            // Run outside the main queue: the target can be paused by its helper
            // while UIKit and provider IPC still need normal run-loop servicing.
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                static NativeCodeMemory memory,quarantine;
                BOOL prepared=nc_create_managed(&memory,16384,TKPrepareLocalArena,NULL,&quarantine);
                NSString *outcome=prepared?@"Prepared and detached; no code executed.":
                    quarantine.quarantined?@"Preparation uncertain; memory retained, guest entry blocked, restart required.":
                    @"Preparation rejected; guest entry blocked.";
                if(prepared && executeProbe) {
                    // Our own two-instruction fixture: mov w0,#42; ret. No
                    // proprietary module is loaded, modified, signed or run.
                    const uint32_t fixture[]={0x52800540,0xd65f03c0};
                    if(nc_write(&memory,0,fixture,sizeof fixture)) {
                        [[setup stringByAppendingString:@"\nPrepared and detached; executing our return-42 fixture…"]
                            writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                        int answer=((int (*)(void))memory.executable)();
                        outcome=answer==42?@"PASS: locally prepared memory executed our return-42 function after confirmed detach.":@"FAIL: fixture returned an unexpected value.";
                    } else outcome=@"FAIL: prepared memory could not receive our fixture.";
                }
                nc_destroy(&memory);
                NSString *result=[setup stringByAppendingFormat:@"\n%@",outcome];
                [result writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                dispatch_async(dispatch_get_main_queue(),^{self.status.text=result;});
            });
        }];
        return;
    }
    if([arguments containsObject:@"--local-arena-probe"]) {
        self.status.text=@"Checking local memory preparation…";
        static NativeCodeMemory memory,quarantine;
        BOOL prepared=nc_create_managed(&memory,16384,TKPrepareLocalArena,NULL,&quarantine);
        NSString *result=prepared?@"Prepared and detached; no code executed.":
            quarantine.quarantined?@"Preparation uncertain; memory retained, guest entry blocked, restart required.":
            @"Preparation rejected; memory released, guest entry blocked. Local authorization is not configured.";
        nc_destroy(&memory);
        self.status.text=result;
        [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/local-arena-probe.txt"]
            atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    if([arguments containsObject:@"--start-local-route-probe"]) {
        self.status.text=@"Starting the approved local route…";
        [self.localAuthorization startAndProbeLocalRoute:^(NSString *result) {
            self.status.text=result;
            [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/start-local-route-probe.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }];
        return;
    }
    if([arguments containsObject:@"--local-pairing-probe"]) {
        self.status.text=@"Verifying the enrolled local identity…";
        [self.localAuthorization startAndVerifyPairing:^(NSString *result) {
            self.status.text=result;
            [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/local-pairing-probe.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }];
        return;
    }
    if([arguments containsObject:@"--local-tunnel-probe"]) {
        self.status.text=@"Verifying the encrypted local developer tunnel…";
        [self.localAuthorization startAndVerifyTunnel:^(NSString *result) {
            self.status.text=result;
            [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/local-tunnel-probe.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }];
        return;
    }
    if([arguments containsObject:@"--local-route-service-probe"]) {
        [TKLocalAuthorization probeLocalRouteService:^(NSString *result) {
            self.status.text=result;
            [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/local-route-service-probe.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }];
        return;
    }
    if([arguments containsObject:@"--remote-pairing-service-probe"]) {
        [TKLocalAuthorization probeRemotePairingService:^(NSString *result) {
            self.status.text=result;
            [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/remote-pairing-service-probe.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }];
        return;
    }
    if([arguments containsObject:@"--direct-service-probe"]) {
        [TKLocalAuthorization probeDirectService:^(NSString *result) {
            self.status.text=result;
            [result writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/direct-service-probe.txt"]
                atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }];
        return;
    }
    if([arguments containsObject:@"--direct-authorization-probe"]) {
        [TKLocalAuthorization probeDirectAccess:^(NSString *result) {
            self.status.text=result;
            NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/direct-authorization-probe.txt"];
            [result writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            fprintf(stderr,"[local-authorization] %s\n",result.UTF8String);
        }];
        return;
    }
#endif
    // Experimental development probe: what iPadOS lets this app reserve.
    if ([arguments containsObject:@"--vm-probe"]) {
        self.status.text=@"Probing virtual-memory reservations…";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSString *report=TKVMProbeReport();
            dispatch_async(dispatch_get_main_queue(),^{ self.status.text=report; });
        });
        return;
    }
    if ([arguments containsObject:@"--sparse-memory-probe"]) {
        self.status.text=@"Testing software address space with our own code…";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSString *report=TKSparseMemoryProbeReport();
            dispatch_async(dispatch_get_main_queue(),^{ self.status.text=report; });
        });
        return;
    }
    if ([arguments containsObject:@"--cpu-probe"]) {
        self.status.text=@"Measuring execution through the signed runtime…";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSString *report=TKCPUProbeReport();
            dispatch_async(dispatch_get_main_queue(),^{ self.status.text=report; });
        });
        return;
    }
    NSString *signedFilePath=nil, *signedFileMode=@"exec";
    unsigned signedFileExpect=0x12345678; BOOL signedFileExpectBad=NO;
    for (NSString *argument in arguments) {
        if ([argument hasPrefix:@"--signed-file-probe="]) signedFilePath=[argument substringFromIndex:20];
        if ([argument hasPrefix:@"--signed-file-probe-mode="]) signedFileMode=[argument substringFromIndex:25];
        if ([argument hasPrefix:@"--signed-file-probe-expect="]) {
            // Strict: reject garbage and values above UINT32_MAX instead of
            // silently probing against a wrong (or 0) expected value. Require a
            // leading digit: strtoul otherwise silently accepts a sign or
            // leading whitespace ('+5', '-0', ' 5'). A leading '0' still admits
            // hex 0x...; the errno/end/UINT32_MAX checks stay.
            const char *text=[argument substringFromIndex:27].UTF8String; char *end=NULL;
            errno=0; unsigned long parsed=strtoul(text,&end,0);
            if(text[0]>='0'&&text[0]<='9' && !*end && !errno && parsed<=UINT32_MAX) signedFileExpect=(unsigned)parsed;
            else signedFileExpectBad=YES;
        }
    }
    if(signedFilePath) {
        if(signedFileExpectBad) { self.status.text=@"--signed-file-probe-expect must be an integer in [0, 0xFFFFFFFF]."; return; }
        if(![signedFilePath isAbsolutePath]) signedFilePath=[NSHomeDirectory() stringByAppendingPathComponent:signedFilePath];
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/signed-file-probe.log"];
        FILE *log=fopen(path.fileSystemRepresentation,"w");
        if(!log) { self.status.text=@"Cannot open signed-file probe log.";return; }
        for (NSString *argument in arguments) if ([argument hasPrefix:@"--probe-run-id="]) fprintf(log,"%s\n",argument.UTF8String);
        BOOL ok=HostSignedFileProbe(signedFilePath.fileSystemRepresentation,signedFileMode.UTF8String,signedFileExpect,log);
        fclose(log);
        self.status.text=ok?@"Signed file-mapped code executed natively.":@"Signed file probe failed. See probe log.";
        return;
    }
    if([arguments containsObject:@"--signed-cache-probe"]) { self.status.text=TKSignedCacheProbeReport();return; }
    if([arguments containsObject:@"--shader-pause-probe"]) { self.status.text=TKShaderPauseProbeReport();return; }
    for (NSString *mode in @[@"wx",@"dual",@"rwx"]) if ([arguments containsObject:[@"--execution-probe=" stringByAppendingString:mode]]) {
        HPMode probe=[mode isEqual:@"dual"] ? HP_DUAL_MAPPING : [mode isEqual:@"rwx"] ? HP_READ_WRITE_EXECUTE : HP_WRITE_THEN_EXECUTE;
        self.status.text=TKExecutionProbeReport(probe,arguments);
        return;
    }
#if TOLKARA_INTEGRATED_AUTH
    if([arguments containsObject:@"--local-game-startup"]) {
        // Always Developer service: it replaces a saved choice or preselection
        // (logged); an unusable or contradicting --execution-mode and any
        // --signed-image are refused.
        if([self refuseInvalidModeArgument] || ![self forceExecutionMode:TKExecutionModeDeveloperService by:@"--local-game-startup"]) return;
        NSString *problem=nil;
        if(TKSignedImagePath(arguments,NSHomeDirectory(),&problem) || problem) {
            [self refuseNativeGame:@"--signed-image is a Local signing container, but --local-game-startup always uses Developer service. Pass only one of them."];
            return;
        }
        [self launchLocalApp:[self appFromArguments]];return;
    }
#endif
    if ([arguments containsObject:@"--native-initializer"] || [arguments containsObject:@"--native-startup"]) {
        [self startNativeDiagnostic:[arguments containsObject:@"--native-startup"]];return;
    }
    NSString *runtime = [NSBundle.mainBundle objectForInfoDictionaryKey:@"TolkaraGuestRuntime"];
    if ([runtime isEqualToString:@"emulated"]) {
        BOOL importFromArguments=!self.consumedImportArgument;
        self.consumedImportArgument=YES;
        TKAppLibrary *library=self.library;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error=nil;
            TKApp *app=nil;
            // Simulator/developer staging is separate from the installed app:
            // keep a copy, as the file is replaced by the next staging run.
            if (importFromArguments) for (NSString *argument in arguments) if ([argument hasPrefix:@"--import-module="]) {
                NSString *source=[argument substringFromIndex:16];
                if (!source.isAbsolutePath) source=[NSHomeDirectory() stringByAppendingPathComponent:source];
                app=[library importExecutable:source copy:YES error:&error];
            }
            if (!app && !error) app=library.defaultApp;
            NSString *path=app ? [library executablePathForApp:app error:&error] : nil;
            NSString *message=TKLoaderCheck(path,error.localizedDescription?:@"Import an app into the library to begin.");
            dispatch_async(dispatch_get_main_queue(), ^{ self.status.text = message; });
        });
        return;
    }
    self.status.text = @"Unknown guest runtime configuration.";
}
@end

// Where the app's language writes its few lines: the same log as everything else, with the same
// `language` tag, so "which language was in use" is answerable from a device log after the fact.
static void WKLanguageLogSink(NSString *tag, NSString *message) {
    WKLog(tag.UTF8String, @"%@", message);
}

@interface AKHostAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation AKHostAppDelegate
- (UISceneConfiguration *)application:(UIApplication *)a configurationForConnectingSceneSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
    UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default" sessionRole:s.role];
    c.delegateClass = AKHostSceneDelegate.class;
    return c;
}
@end

int main(int argc, char *argv[]) {
    // Before anything else, including before the first line that could go wrong:
    // from here on, an uncaught exception or a fatal signal leaves its reason in
    // Documents/wolkaraforever.log as well as in the system crash report. See
    // WolkaraForeverLog.h for why stderr alone was not enough.
    WKLogStart();
    // The app's language reports what it resolved through this hook, so the service itself stays
    // free of the log and the Mac-side suites can link it. Installed here, before any screen or
    // setting asks for a string.
    WKLocalizationSetLogger(WKLanguageLogSink);
    @autoreleasepool {
        // Preserve early low ranges for locally mapped routes only. An attached
        // enabler must see the untouched address map and must not be queried here.
        if (!hd_debugger_attached()) {
            NSArray<NSString *> *arguments=NSProcessInfo.processInfo.arguments;
            if (![arguments containsObject:TKExecutionModeSaveArgument]) {
                TKExecutionMode mode=TKWolkaraForeverExecutionMode(arguments,NSUserDefaults.standardUserDefaults,
                    [NSBundle.mainBundle objectForInfoDictionaryKey:TKExecutionModePreselectionKey],NULL);
                if (mode==TKExecutionModeLocalSigning || mode==TKExecutionModeDeveloperService)
                    nc_reserve_low_ranges();
            }
        }
        [TKBattleNetSession beginProcess];
        // The saved game password, which belongs to the experimental Battle.net login: it answers
        // the keyboard's requests from here on and tells it whether the key may be offered.
        [TKBattleNetSavedPassword begin];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AKHostAppDelegate.class));
    }
}
