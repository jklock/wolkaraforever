#import "WoWViewController.h"
#import "Client.h"
#import "BattleNetBrowser.h"
#import "BattleNetSavedPassword.h"
#import "BattleNetSession.h"
#import "AddonManager.h"
#import "AddonInstallQueue.h"
#import "../Voice/VoiceViewController.h"
#import "../Voice/VoiceTestViewController.h"
#import "../Voice/ControllerTouchpadViewController.h"
#import "../App/WolkaraForeverLog.h"
#import "../App/WolkaraForeverTheme.h"
#import "../App/WKLocalization.h"
#import "Installation.h"
#import "DeviceProfile.h"
#import "DownloadStatus.h"
#import "ForeverUI.h"
#import "BatterySaverOptionsViewController.h"
#import "AddonDiagnosticsViewController.h"
#import "Updater.h"
#import "CASC.h"
#import "UpdateLock.h"
#import "../App/LaunchProgressView.h"
#import "../Controller/ControllerInspector.h"
#import "../Input/InputRouter.h"
// The interface-mode rule, from its one definition: the overlay puts this same source in this
// target, so the launcher and the guest cannot disagree about what "auto" means.
#import "InterfaceMode.h"
// Battery Saver's stored choice and the rule that turns it into a frame rate. The same source
// is compiled into the Metal and AppKit adapters, so the submenu and the cap cannot disagree.
#import "BatterySaverPolicy.h"
// The arrangement the on-screen controls read, as data: the same functions the adapter uses, so
// a choice made here is what the next guest starts with.
#import "LayoutStore.h"
// The game's sound without iOS's HAL: the switch's key, from the one header both audio adapters read it with.
#import "AKAudioModel.h"
#import <GameController/GameController.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static UIColor *Gold(void) { return [UIColor colorWithRed:0.88 green:0.73 blue:0.43 alpha:1]; }
// One grey for every row that cannot be used, so a page in a transient state
// reads as one thing instead of a mix of dimmed and full-strength text.
static UIColor *RowGrey(void) { return [UIColor colorWithWhite:0.55 alpha:1]; }
static UIColor *Muted(void) { return [UIColor colorWithRed:0.66 green:0.72 blue:0.78 alpha:1]; }
// The game's download languages, named in the app's own language: a German-speaking user
// choosing what World of Warcraft downloads needs to read the choice, and the row above it
// is the same row in the same language.
static NSString *TKWoWLocaleName(NSString *locale) {
    static NSArray<NSString *> *known; static dispatch_once_t once;
    dispatch_once(&once, ^{ known = @[@"enUS", @"frFR", @"esES", @"deDE", @"zhCN"]; });
    return WKLocalized([@"locale." stringByAppendingString:[known containsObject:locale] ? locale : @"enUS"]);
}
// No saved choice yet: start from the language the installed game is already in (a copy
// pushed from a Mac keeps its Config.wtf), then from the device's own language, then
// English. Starting from English would make the first check plan an English download
// over a French or German installation.
static NSString *TKWoWDefaultLocale(NSDictionary *product) {
    NSArray<NSString *> *supported=@[@"enUS", @"frFR", @"esES", @"deDE", @"zhCN"];
    NSString *documents=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *folder=[product[@"folder"] isKindOfClass:NSString.class] ? product[@"folder"] : nil;
    if (documents.length && folder.length) {
        NSString *config=[[[[documents stringByAppendingPathComponent:@"World of Warcraft"]
            stringByAppendingPathComponent:folder] stringByAppendingPathComponent:@"WTF"]
            stringByAppendingPathComponent:@"Config.wtf"];
        NSString *text=[NSString stringWithContentsOfFile:config encoding:NSUTF8StringEncoding error:nil];
        for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            if (![line hasPrefix:@"SET textLocale "]) continue;
            NSArray<NSString *> *parts=[line componentsSeparatedByString:@"\""];
            if (parts.count>=2 && [supported containsObject:parts[1]]) return parts[1];
        }
    }
    for (NSString *identifier in NSLocale.preferredLanguages) {
        NSString *primary=[[identifier stringByReplacingOccurrencesOfString:@"_" withString:@"-"]
            componentsSeparatedByString:@"-"].firstObject.lowercaseString;
        if ([primary isEqual:@"fr"]) return @"frFR";
        if ([primary isEqual:@"de"]) return @"deDE";
        if ([primary isEqual:@"es"]) return @"esES";
        if ([primary isEqual:@"zh"]) return @"zhCN";
        if ([primary isEqual:@"en"]) return @"enUS";
    }
    return @"enUS";
}
static NSString *TKWoWRegionName(NSString *region) {
    static NSArray<NSString *> *known; static dispatch_once_t once;
    dispatch_once(&once, ^{ known = @[@"eu", @"us", @"kr", @"tw", @"cn"]; });
    return WKLocalized([@"region." stringByAppendingString:[known containsObject:region] ? region : @"eu"]);
}
static UILabel *Label(CGFloat size, UIFontWeight weight, UIColor *color) {
    UILabel *label=[UILabel new]; label.numberOfLines=0; label.textColor=color;
    label.font=[[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight]];
    label.adjustsFontForContentSizeCategory=YES;
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    return label;
}
static UIStackView *Stack(NSArray<UIView *> *views, CGFloat spacing) {
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis=UILayoutConstraintAxisVertical; stack.spacing=spacing; return stack;
}
// The Forever UI file operations are disk work: a backup reads the whole WTF and
// Interface trees, and a restore extracts and checks them. None of it belongs on
// the main thread, so every one runs here and reports back on the main thread.
static dispatch_queue_t TKForeverUIQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once, ^{ queue=dispatch_queue_create("org.tolkara.forever-ui", DISPATCH_QUEUE_SERIAL); });
    return queue;
}


// A settings row that reads as a switch, not as a command: the words stay the
// same and the control says whether it is on. iOS draws the switch; the row only
// supplies the label and the state.
@interface TKWoWSwitchRow : UIView
@property(nonatomic, readonly) UILabel *titleLabel;
@property(nonatomic, readonly) UISwitch *toggle;
@property(nonatomic, getter=isEnabled) BOOL enabled;
- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier
                       target:(id)target action:(SEL)action;
// The words are fixed and the control says the state, so a language change rewrites both
// the label and the switch's own accessibility label with it.
- (void)applyTitle:(NSString *)title;
@end
@implementation TKWoWSwitchRow
- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier
                       target:(id)target action:(SEL)action {
    if ((self=[super initWithFrame:CGRectZero])) {
        self.accessibilityIdentifier=identifier;
        _titleLabel=Label(17,UIFontWeightRegular,UIColor.whiteColor);
        _titleLabel.text=title;
        _titleLabel.accessibilityIdentifier=[identifier stringByAppendingString:@".label"];
        _titleLabel.isAccessibilityElement=NO;
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        _toggle=[UISwitch new];
        _toggle.onTintColor=Gold();
        _toggle.accessibilityLabel=title;
        _toggle.accessibilityIdentifier=[identifier stringByAppendingString:@".switch"];
        [_toggle addTarget:target action:action forControlEvents:UIControlEventValueChanged];
        [_toggle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row=[[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel,_toggle]];
        row.axis=UILayoutConstraintAxisHorizontal;
        row.alignment=UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints=NO;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            // The same 12-point inset the button rows use, so the switch lines up
            // with their text.
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
            [row.topAnchor constraintEqualToAnchor:self.topAnchor],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:38],
        ]];
    }
    return self;
}
- (void)setEnabled:(BOOL)enabled {
    _enabled=enabled;
    _toggle.enabled=enabled;
    // The label follows the row, and the control only shows its own off/on
    // colour: no alpha on the row, which used to make an enabled switch look
    // the same as a disabled one. Gold is what every other usable row uses, so
    // an on/off row reads like the buttons above and below it.
    _titleLabel.textColor=enabled?Gold():RowGrey();
}
- (void)applyTitle:(NSString *)title {
    _titleLabel.text=title;
    _toggle.accessibilityLabel=title;
}
@end

@interface TKWoWViewController () <UIDocumentPickerDelegate>
- (BOOL)inFront;
@end

// Drawing an area the on-screen controls must leave alone. The rectangle is read in the same
// normalised space the layout stores, so what is drawn is exactly what the overlay honours.
@interface TKAreaPickerViewController : UIViewController
@property(nonatomic, copy) void (^onArea)(CGRect area);
@end
@implementation TKAreaPickerViewController {
    UIView *_selection;
    CGPoint _start;
    CGRect _drawn;
    BOOL _hasArea;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor=[UIColor colorWithWhite:0 alpha:0.55];
    UILabel *hint=[UILabel new];
    hint.text=WKLocalized(@"home.launcher.interfaceSetup.reserve.hint");
    hint.numberOfLines=0; hint.textAlignment=NSTextAlignmentCenter;
    hint.textColor=UIColor.whiteColor;
    hint.font=[UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    hint.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:hint];
    _selection=[UIView new];
    _selection.userInteractionEnabled=NO;
    _selection.backgroundColor=[UIColor colorWithWhite:1 alpha:0.12];
    _selection.layer.borderColor=UIColor.systemYellowColor.CGColor;
    _selection.layer.borderWidth=2; _selection.layer.cornerRadius=8;
    [self.view addSubview:_selection];
    [self.view addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(draw:)]];
    UIButton *cancel=[UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:WKLocalized(@"common.cancel") forState:UIControlStateNormal];
    [cancel addTarget:self action:@selector(dismissSelf) forControlEvents:UIControlEventTouchUpInside];
    UIButton *save=[UIButton buttonWithType:UIButtonTypeSystem];
    [save setTitle:WKLocalized(@"common.ok") forState:UIControlStateNormal];
    save.titleLabel.font=[UIFont boldSystemFontOfSize:17];
    [save addTarget:self action:@selector(confirm) forControlEvents:UIControlEventTouchUpInside];
    for (UIButton *button in @[cancel,save]) {
        button.translatesAutoresizingMaskIntoConstraints=NO; [self.view addSubview:button];
    }
    [NSLayoutConstraint activateConstraints:@[
        [hint.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:24],
        [hint.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [hint.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [save.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-20],
        [save.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [cancel.bottomAnchor constraintEqualToAnchor:save.topAnchor constant:-8],
        [cancel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor]]];
}
- (void)draw:(UIPanGestureRecognizer *)pan {
    CGPoint point=[pan locationInView:self.view];
    if (pan.state==UIGestureRecognizerStateBegan) { _start=point; _hasArea=YES; }
    if (!_hasArea) return;
    _drawn=CGRectMake(MIN(_start.x,point.x),MIN(_start.y,point.y),
                      fabs(point.x-_start.x),fabs(point.y-_start.y));
    _selection.frame=_drawn;
}
- (void)confirm {
    CGSize size=self.view.bounds.size;
    if (!_hasArea || size.width<=0 || size.height<=0) { [self dismissSelf]; return; }
    CGRect area=CGRectMake(_drawn.origin.x/size.width,_drawn.origin.y/size.height,
                           _drawn.size.width/size.width,_drawn.size.height/size.height);
    // Too small to mean anything: closing rather than reserving a sliver.
    if (area.size.width<0.02 || area.size.height<0.02) { [self dismissSelf]; return; }
    void (^onArea)(CGRect)=self.onArea;
    [self dismissViewControllerAnimated:YES completion:^{ if (onArea) onArea(area); }];
}
- (void)dismissSelf { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

@implementation TKWoWViewController {
    TKAppLibrary *_library;
    TKWoWClient *_client;
    NSDictionary *_product, *_plan;
    TKWoWInstallation *_installation;
    NSString *_region, *_locale;
    NSError *_error;
    NSDate *_checkedAt;
    NSTimeInterval _readyUntil;
    NSUInteger _generation;
    BOOL _busy, _updating, _updateError, _starting, _running, _browserSignInPresented;
    // A Forever UI file operation is running (backup, reset, restore, gamepad).
    // The rows are disabled while it runs and every handler rechecks it.
    BOOL _uiOperation, _gamepadChangePending;
    // A backup or restore of the add-ons, and the row that started it.
    NSProgress *_addonProgress;
    UIButton *_addonProgressButton;
    NSTimer *_addonProgressTimer;
    // The player chose to play once the add-ons being installed are done.
    TKApp *_launchAfterAddons;
    BOOL _gamepadEnabled;
    // The game files are read once, when the launcher first appears. Not on every
    // appearance: leaving a popup used to send us straight back to the network.
    BOOL _checkedThisLaunch;
    BOOL _resumeCheck, _launchWhenReady, _checkOwnsIdleTimer, _previousIdleTimerDisabled;
    // Whether this page has been told the app is in front, since the last time it was told it
    // is not. The page's own foreground/background notifications are what a device gives it,
    // and they are also the only thing a fixture can give it: simctl launches the fixture in a
    // state UIKit reports as Inactive for its whole life, so a bare applicationState test would
    // refuse every resume in the fixture while working on a device.
    BOOL _sawActive;
    NSString *_startupFailure;
    UILabel *_updatesLabel;
    NSString *_updatePhase;
    uint64_t _updateDone, _updateTotal;
    double _downloadMBps;
    UIProgressView *_progressBar;
    CAGradientLayer *_background;
    UIStackView *_columns;
    UIScrollView *_homeScroll;
    BOOL _revealStartupStatus;
    BOOL _startupRevealScheduled;
    NSLayoutConstraint *_markWidth;
    UIStackView *_gridRow1, *_gridRow2, *_gridRow3, *_topRow;
    UILabel *_stateLabel, *_detailLabel, *_versionLabel;
    UIButton *_editionButton, *_preferencesButton, *_languageButton, *_browserLoginButton, *_addonsButton, *_addonsDirectoryButton,
        *_voiceButton, *_voiceTestButton, *_touchpadButton, *_permissionsButton, *_primaryButton,
        *_macEverButton, *_backupButton, *_resetButton, *_restoreButton, *_settingsFolderButton,
        *_renderProfileButton, *_deviceProfileButton, *_batterySaverButton, *_interfaceModeButton,
        *_addonsBackupButton, *_addonsRestoreButton,
        *_layoutCreateButton, *_layoutRestoreButton, *_layoutBackupButton;
    // The section headings, by their box's identifier, so a language change can rewrite
    // them where they were made instead of rebuilding the page.
    NSMutableDictionary<NSString *, UILabel *> *_headings;
    TKWoWSwitchRow *_gamepadRow, *_batterySaverModeRow;
    UIButton *_interfaceSetupButton;
    // Set while the layout-import picker is up, so a document chosen there is read as a layout
    // backup and never mistaken for the UI restore's snapshot.
    BOOL _layoutImportPending;
    // Set for exactly one start by the login sheet's "sign in with the saved password": that
    // launch must reach the game's own password field instead of opening the sign-in browser.
    BOOL _useSavedPassword;
    NSString *_backupsDirectory;
    UIView *_markView;
    NSLayoutConstraint *_markCap;
    UIBarButtonItem *_refreshItem;
    UIActivityIndicatorView *_activity;
}
- (instancetype)initWithLibrary:(TKAppLibrary *)library {
    if (!(self=[super initWithNibName:nil bundle:nil])) return nil;
    _library=library; self.title=@"";
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    _product=TKWoWProducts()[0];
    for (NSDictionary *p in TKWoWProducts()) if ([p[@"id"] isEqual:[defaults stringForKey:@"WoWProduct"]]) _product=p;
    _region=[defaults stringForKey:@"WoWRegion"]?:@"eu";
    if (![@[@"eu",@"us",@"kr",@"tw",@"cn"] containsObject:_region]) _region=@"eu";
    _locale=[defaults stringForKey:@"WoWLocale"]?:TKWoWDefaultLocale(_product);
    if (![@[@"enUS",@"frFR",@"esES",@"deDE",@"zhCN"] containsObject:_locale]) _locale=@"enUS";
    return self;
}
- (UIButton *)button:(NSString *)identifier action:(SEL)action {
    UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];
    button.accessibilityIdentifier=identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}
// The page's own section heading: the small uppercase label the edition line
// always used, now naming each group of rows.
- (UILabel *)heading:(NSString *)text {
    UILabel *label=Label(17,UIFontWeightSemibold,Muted());
    label.text=text.uppercaseString;
    return label;
}
// One section, in its own box: the heading and its rows share a panel with the
// page's own border and fill, so the eye can find a group without a long column
// of loose rows. The heading's words come from -localize, which is also what a
// language change runs, so the heading follows the app language like every other
// label on the page.
- (UIView *)sectionBoxWithIdentifier:(NSString *)identifier rows:(NSArray<UIView *> *)rows {
    UIView *box=[UIView new];
    box.accessibilityIdentifier=identifier;
    box.translatesAutoresizingMaskIntoConstraints=NO;
    box.backgroundColor=[UIColor colorWithRed:0.055 green:0.085 blue:0.125 alpha:1];
    box.layer.cornerRadius=14;
    box.layer.borderWidth=1;
    box.layer.borderColor=[Gold() colorWithAlphaComponent:0.18].CGColor;
    UILabel *heading=[self heading:@""];
    heading.accessibilityIdentifier=[identifier stringByReplacingOccurrencesOfString:@"wow.box."
                                                                          withString:@"wow.heading."];
    if (!_headings) _headings=[NSMutableDictionary new];
    _headings[identifier]=heading;
    UIStackView *stack=Stack([@[heading] arrayByAddingObjectsFromArray:rows],8);
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    [box addSubview:stack];
    // The rows decide the card's height. There used to be a flexible spacer at the foot of this
    // stack, added so that a card stretched to match a taller neighbour kept its rows together at
    // the top; that reserved blank space at the bottom of every card even when nothing needed it.
    // The same result now comes from the bottom constraint: it is satisfied exactly while the
    // card is its natural height, and gives way (priority 250) when a two-column row stretches
    // the card, which leaves the rows where they were - at the top.
    NSLayoutConstraint *exact=[stack.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-14];
    exact.priority=250;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:box.topAnchor constant:14],
        [stack.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:box.bottomAnchor constant:-14],
        exact,
    ]];
    return box;
}
// Two boxes side by side on a wide screen, stacked when there is no room.
- (UIStackView *)boxRow:(NSArray<UIView *> *)boxes {
    UIStackView *row=[[UIStackView alloc] initWithArrangedSubviews:boxes];
    row.axis=UILayoutConstraintAxisHorizontal;
    row.distribution=UIStackViewDistributionFillEqually;
    row.alignment=UIStackViewAlignmentFill;
    row.spacing=16;
    return row;
}
// The cell beside a card that has no neighbour: nothing, but the same width, so the page keeps
// its grid instead of stretching one card across the column and reading as a footer.
// The layer's mark, where the wordmark used to sit. It is drawn at the top
// row's width, so it grows and shrinks with the window, with one cap: it may
// never take more than a fifth of the height, so the boxes below it always have
// room. The aspect constraint is optional for that reason — when the cap
// applies, the picture letterboxes rather than fighting the column's width.
//
// The cap spans this view and the controller's, so it can only be activated once
// the two share an ancestor. Here the picture is still unattached, and UIKit
// raises "no common ancestor" for exactly that — which aborts the app at launch,
// measured on 2026-10-16. The cap is therefore kept and switched on from
// -viewDidLayoutSubviews, by which time the column has been added to the scroll
// view.
- (UIView *)markView {
    UIImage *image=[UIImage imageNamed:@"WolkaraForeverLogo"];
    if (image) {
        UIImageView *view=[[UIImageView alloc] initWithImage:image];
        view.contentMode=UIViewContentModeScaleAspectFit;
        view.accessibilityIdentifier=@"wow.logo";
        view.accessibilityLabel=@"WolkaraForever";
        // The picture's own pixel size is far larger than the column, so its
        // intrinsic size must not be allowed to argue with the constraints below.
        [view setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
        [view setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
        NSLayoutConstraint *aspect=[view.widthAnchor constraintEqualToAnchor:view.heightAnchor
            multiplier:image.size.width/image.size.height];
        aspect.priority=999;
        aspect.active=YES;
        _markCap=[view.heightAnchor constraintLessThanOrEqualToAnchor:self.view.heightAnchor
            multiplier:0.20];
        return view;
    }
    // No artwork in this build: say the name rather than show an empty gap.
    UILabel *label=Label(37,UIFontWeightBold,Gold()); label.text=@"WOLKAREFOREVER";
    label.numberOfLines=1;
    label.adjustsFontSizeToFitWidth=YES;
    label.minimumScaleFactor=0.45;
    UIFontDescriptor *serif=[[UIFont systemFontOfSize:37 weight:UIFontWeightBold].fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignSerif];
    if (serif) label.font=[[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle] scaledFontForFont:[UIFont fontWithDescriptor:serif size:37]];
    label.accessibilityIdentifier=@"wow.title";
    return label;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [self migratePhoneRenderProfile];
    self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    self.view.backgroundColor=[UIColor colorWithRed:0.025 green:0.045 blue:0.075 alpha:1];
    _background=[CAGradientLayer layer];
    _background.colors=@[(id)[UIColor colorWithRed:0.035 green:0.085 blue:0.13 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.02 green:0.03 blue:0.055 alpha:1].CGColor];
    _background.startPoint=CGPointMake(0,0); _background.endPoint=CGPointMake(1,1);
    [self.view.layer insertSublayer:_background atIndex:0];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
        style:UIBarButtonItemStylePlain target:self action:@selector(settings)];
    self.navigationItem.rightBarButtonItem.accessibilityIdentifier=@"wow.settings";
    _refreshItem=[[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
        style:UIBarButtonItemStylePlain target:self action:@selector(refresh)];
    _refreshItem.accessibilityIdentifier=@"wow.refresh";
    self.navigationItem.leftBarButtonItem=_refreshItem;

    // Battery-saving sound is no longer a choice. It is a performance fix - the game's own
    // mixer instead of iOS's Bluetooth audio HAL, which took a quarter of a core - so it is on
    // for every launch, including one that switched it off while it was still a row.
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:AKAudioAvoidHALDefaultsKey];

    // Identity and the play surface share the top of the page; the four
    // sections sit in boxes underneath both, so the whole page fits without
    // scrolling on an iPad instead of a column that has to be scrolled.
    _markView=[self markView];
    _editionButton=[self button:@"wow.edition" action:@selector(chooseEdition)];
    _preferencesButton=[self button:@"wow.preferences" action:@selector(preferences)];
    // The app's own language, beside the game's. Separate rows on purpose: one changes
    // WolkaraForever's labels, the other changes what World of Warcraft downloads, and a
    // single row for both would be the exact confusion this page has to avoid.
    _languageButton=[self button:@"wow.language" action:@selector(chooseAppLanguage)];
    _browserLoginButton=[self button:@"wow.browserLogin" action:@selector(browserLoginSettings)];
    _addonsButton=[self button:@"wow.addons.manage" action:@selector(manageAddons)];
    // Mac-Ever is a Forever-compatible add-on that is downloaded from CurseForge
    // by the person using Safari, then installed with the row above. No scrape,
    // no embedded download URL, and opening the page is not an installation.
    // The recommended add-ons for the chosen interface. The row opens the Add-On Manager,
    // where the package is chosen and installed explicitly; it never installs silently.
    _macEverButton=[self button:@"wow.addons.macEver" action:@selector(openRecommendedAddons)];
    _addonsDirectoryButton=[self button:@"wow.addons.directory" action:@selector(openAddonDirectory)];
    // The whole add-on folder, in one ZIP and back again. Two rows and nothing else: there is
    // no list to keep in step, no check that runs while the page is open, and no state that can
    // sit at "updating" - a backup is made when this row is pressed and a restore happens when
    // that one is.
    _addonsBackupButton=[self button:@"wow.addons.backup" action:@selector(backupAddons)];
    _addonsRestoreButton=[self button:@"wow.addons.restore" action:@selector(restoreAddons)];
    // Straight to this app's own page in Settings, which is where the Microphone and Speech Recognition
    // switches live. Available before the game is installed, because it is a setting and not a game
    // action - and it is the only place those switches can be changed.
    _permissionsButton=[self button:@"wow.permissions" action:@selector(openPermissions)];
    _voiceButton=[self button:@"wow.voice" action:@selector(manageVoice)];
    _voiceTestButton=[self button:@"wow.voice.test" action:@selector(testVoice)];
    _touchpadButton=[self button:@"wow.touchpad" action:@selector(configureTouchpad)];
    _backupButton=[self button:@"wow.performance.backup" action:@selector(backupUI)];
    _resetButton=[self button:@"wow.performance.reset" action:@selector(resetGraphics)];
    _restoreButton=[self button:@"wow.performance.restore" action:@selector(restoreUI)];
    _gamepadRow=[[TKWoWSwitchRow alloc] initWithTitle:@"" identifier:@"wow.performance.gamepad"
        target:self action:@selector(gamepadChanged:)];
    // Battery Saver is one switch and one page. The switch is the decision - off is full
    // performance, and nothing in the options is installed - while the page keeps the two
    // choices that only matter when it is on. The page is reachable either way: the choices are
    // remembered on their own, and setting them up is not something that should require the
    // feature to be on first. Both apply to the *next* launch.
    _batterySaverModeRow=[[TKWoWSwitchRow alloc] initWithTitle:@"" identifier:@"wow.performance.batterySaverMode"
        target:self action:@selector(batterySaverModeChanged:)];
    _batterySaverButton=[self button:@"wow.performance.batterySaver" action:@selector(openBatterySaverOptions)];
    _renderProfileButton=[self button:@"wow.performance.renderProfile" action:@selector(chooseRenderProfile)];
    _deviceProfileButton=[self button:@"wow.performance.deviceProfile" action:@selector(chooseDeviceProfile)];
    _settingsFolderButton=[self button:@"wow.performance.settingsFolder" action:@selector(openSettingsFolder)];
    // The interface this launcher drives. One setting, one row: it writes the single key the
    // guest reads and never touches an installed package.
    _interfaceModeButton=[self button:@"wow.launcher.interfaceMode" action:@selector(chooseInterfaceMode)];
    // The arrangement the on-screen controls use, as four rows instead of one sheet with
    // everything behind it: make one from a starting point, change the one in use, put a saved
    // one back, or keep a copy of it outside the app. All of it is data the layout owns.
    _layoutCreateButton=[self button:@"wow.launcher.layoutCreate" action:@selector(createInterfaceSetup)];
    _interfaceSetupButton=[self button:@"wow.launcher.interfaceSetup" action:@selector(chooseInterfaceSetup)];
    _layoutRestoreButton=[self button:@"wow.launcher.layoutRestore" action:@selector(restoreInterfaceSetup)];
    _layoutBackupButton=[self button:@"wow.launcher.layoutBackup" action:@selector(backupInterfaceSetup)];

    // Five sections, as boxes, in the order they are read. The compatibility note belongs to
    // the edition it is about, so it lives in that box rather than loose on the page. The
    // render and overlay choices are their own card, beside the game-file tools rather than
    // mixed into them: one group changes how this app draws, the other edits the game's own
    // files, and keeping them apart is what makes either safe to press. Every word in them
    // comes from -localize, below, which is also what a language change runs.
    UIView *editionBox=[self sectionBoxWithIdentifier:@"wow.box.edition"
        rows:@[_editionButton,_preferencesButton,_languageButton,_browserLoginButton]];
    UIView *addonsBox=[self sectionBoxWithIdentifier:@"wow.box.addons"
        rows:@[_addonsButton,_addonsDirectoryButton,_addonsBackupButton,_addonsRestoreButton]];
    UIView *voiceBox=[self sectionBoxWithIdentifier:@"wow.box.voice"
        rows:@[_permissionsButton,_voiceButton,_touchpadButton,_voiceTestButton]];
    UIView *profileBox=[self sectionBoxWithIdentifier:@"wow.box.profile"
        rows:@[_deviceProfileButton,_renderProfileButton,_batterySaverModeRow,_batterySaverButton]];
    // The gamepad switch is the first decision in the UI card: it changes whether the game
    // exposes its controller interface. Backup precedes Restore because restore replaces data.
    UIView *performanceBox=[self sectionBoxWithIdentifier:@"wow.box.performance"
        rows:@[_gamepadRow,_backupButton,_restoreButton,_resetButton,_settingsFolderButton]];
    // The sixth card, in the cell that used to be the grid's spacer: the interface mode, and
    // the one place the recommendation row's own card sends a person to install it. It sits
    // beside UI Manager on a wide page and after it on a narrow one, and it changes no other
    // card's width, inset or order.
    UIView *launcherManagerBox=[self sectionBoxWithIdentifier:@"wow.box.launcherManager"
        rows:@[_interfaceModeButton, _layoutCreateButton, _interfaceSetupButton,
               _layoutRestoreButton, _layoutBackupButton]];

    _activity=[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _activity.color=Gold(); _activity.hidesWhenStopped=YES;
    _stateLabel=Label(17,UIFontWeightSemibold,UIColor.whiteColor); _stateLabel.accessibilityIdentifier=@"wow.status";
    UIStackView *stateRow=[[UIStackView alloc] initWithArrangedSubviews:@[_activity,_stateLabel]];
    stateRow.axis=UILayoutConstraintAxisHorizontal; stateRow.spacing=10;
    // A hidden activity indicator retains its 20pt intrinsic height. Center
    // it rather than stretching/compressing both views to that same height.
    stateRow.alignment=UIStackViewAlignmentCenter;
    [_activity setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _detailLabel=Label(17,UIFontWeightRegular,Muted()); _detailLabel.accessibilityIdentifier=@"wow.detail";
    _versionLabel=Label(17,UIFontWeightRegular,Muted()); _versionLabel.accessibilityIdentifier=@"wow.version";
    _progressBar=[[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progressBar.progressTintColor=Gold(); _progressBar.accessibilityIdentifier=@"wow.progress";
    _launchProgress=[TKLaunchProgressView new];
    _launchProgress.accessibilityIdentifier=@"wow.elapsed";
    _diagnosticsButton=[self button:@"wow.diagnostics" action:@selector(diagnostics)];
    _diagnosticsButton.tintColor=Gold(); _diagnosticsButton.hidden=YES;
    UIStackView *status=Stack(@[stateRow,_detailLabel,_progressBar,_launchProgress,_versionLabel,_diagnosticsButton],10);
    status.layoutMargins=UIEdgeInsetsMake(20,20,20,20); status.layoutMarginsRelativeArrangement=YES;
    status.backgroundColor=[UIColor colorWithRed:0.07 green:0.105 blue:0.15 alpha:1];
    status.layer.cornerRadius=16; status.layer.borderWidth=1;
    status.layer.borderColor=[Gold() colorWithAlphaComponent:0.24].CGColor;
    _primaryButton=[self button:@"wow.primary" action:@selector(primaryAction)];
    [_primaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:52].active=YES;
    _updatesLabel=Label(17,UIFontWeightRegular,Muted()); _updatesLabel.accessibilityIdentifier=@"wow.updates";
    // Exactly one supporting line below Play in the idle state. The startup note that used to
    // sit under it was a second line of passive copy on a page whose own status panel already
    // says how starting works; it is gone rather than hidden, so nothing reserves space for it.
    UIStackView *right=Stack(@[status,_primaryButton,_updatesLabel],12);
    // The top of the page: the mark on the left, what the launcher is doing and
    // the Play button on the right. The boxes go underneath both.
    UIStackView *top=[[UIStackView alloc] initWithArrangedSubviews:@[_markView,right]];
    top.axis=UILayoutConstraintAxisHorizontal; top.spacing=28; top.alignment=UIStackViewAlignmentTop;
    top.accessibilityIdentifier=@"wow.top";
    _topRow=top;
    _markWidth=[_markView.widthAnchor constraintEqualToAnchor:top.widthAnchor multiplier:0.30];
    _markWidth.active=YES;
    _gridRow1=[self boxRow:@[editionBox,addonsBox]];
    _gridRow2=[self boxRow:@[voiceBox,profileBox]];
    // The fifth and sixth cards share the last row. The sixth used to be an empty cell whose
    // only job was to keep the fifth card the same width as the ones above it; now it holds
    // the Launcher Manager, so the same geometry carries a card instead of a blank.
    _gridRow3=[self boxRow:@[performanceBox,launcherManagerBox]];
    UIStackView *grid=Stack(@[_gridRow1,_gridRow2,_gridRow3],16);
    grid.accessibilityIdentifier=@"wow.grid";
    // The recommended-add-ons control is retained but not part of any card. It is given no
    // place on the page; it exists so its action stays reachable, which is what the tests and
    // the Add-on Manager's own Browse tab use.
    [self.view addSubview:_macEverButton];
    _columns=Stack(@[top,grid],20); _columns.accessibilityIdentifier=@"wow.columns";
    _columns.alignment=UIStackViewAlignmentFill;

    UIScrollView *scroll=[UIScrollView new]; scroll.accessibilityIdentifier=@"wow.scroll";
    _homeScroll=scroll;
    scroll.translatesAutoresizingMaskIntoConstraints=NO; [self.view addSubview:scroll];
    _columns.translatesAutoresizingMaskIntoConstraints=NO; [scroll addSubview:_columns];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [_columns.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [_columns.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [_columns.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:24],
        [_columns.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-24],
        [_columns.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-48]
    ]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(addonJobsChanged)
        name:TKAddonInstallQueueDidChangeNotification object:TKAddonInstallQueue.shared];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(foreground:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(inactive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(background:)
        name:UIApplicationDidEnterBackgroundNotification object:nil];
    // The app language can change from this page's own row, so the page rewrites its words
    // where they are instead of being rebuilt: the game-file check it has already done and
    // the installation it is showing stay exactly as they were.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appLanguageChanged:)
        name:WKLocalizationDidChangeNotification object:nil];
    [self localize];

    [self render];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    UINavigationBarAppearance *appearance=[UINavigationBarAppearance new]; [appearance configureWithOpaqueBackground];
    appearance.backgroundColor=[UIColor colorWithRed:0.025 green:0.045 blue:0.075 alpha:1];
    appearance.titleTextAttributes=@{NSForegroundColorAttributeName:Gold()};
    self.navigationItem.standardAppearance=appearance; self.navigationItem.scrollEdgeAppearance=appearance;
    self.navigationItem.compactAppearance=appearance;
    self.navigationController.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    self.navigationController.navigationBar.prefersLargeTitles=NO;
    self.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
    self.navigationController.navigationBar.tintColor=Gold();
}
- (void)revealStartupStatusRegion {
    if (!_revealStartupStatus || (!_starting && !_startupFailure.length) || !_homeScroll.window) return;
    UIView *last = _starting ? _launchProgress : _diagnosticsButton;
    if (last.hidden) return;
    CGRect target = CGRectUnion([_detailLabel convertRect:_detailLabel.bounds toView:_homeScroll],
        [last convertRect:last.bounds toView:_homeScroll]);
    [_homeScroll scrollRectToVisible:CGRectInset(target, 0, -8) animated:NO];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _background.frame=self.view.bounds;
    // The mark's height cap was made in -markView, before the picture had a
    // superview. Now it does, so the two ends have an ancestor and it can be
    // switched on; once only, because switching it on lays out again.
    if (_markCap && !_markCap.active) _markCap.active=YES;
    BOOL horizontal=self.view.bounds.size.width>=700 && !UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    // Two boxes side by side when there is room, one column otherwise - which is the iPhone in
    // portrait, and an iPad at the largest text sizes. The page itself is always a single
    // vertical column, and the boxes keep their order however they are laid out.
    for (UIStackView *row in @[_gridRow1,_gridRow2,_gridRow3]) {
        row.axis=horizontal?UILayoutConstraintAxisHorizontal:UILayoutConstraintAxisVertical;
        row.distribution=horizontal?UIStackViewDistributionFillEqually:UIStackViewDistributionFill;
    }
    // The mark sits beside the status when there are two columns to fill. Stacked, the status
    // takes the full width and the mark goes above it, so the Play button is never squeezed.
    _topRow.axis=horizontal?UILayoutConstraintAxisHorizontal:UILayoutConstraintAxisVertical;
    _markWidth.active=horizontal;
    if (_renderProfileButton && [self thisDeviceProfile].family==TKDeviceFamilyPhone) {
        NSString *title=WKLocalizedFormat(@"home.performance.renderProfile",[self renderProfileDescription]);
        if (![_renderProfileButton.configuration.title isEqual:title])
            [self configureButton:_renderProfileButton title:title filled:NO];
    }
    if (_revealStartupStatus && (_starting || _startupFailure.length) && _homeScroll.window) {
        [self revealStartupStatusRegion];
        // Stack-view intrinsic sizes can settle after this callback, especially
        // when a large-text page is first attached. Coalesce one follow-up turn.
        if (!_startupRevealScheduled) {
            _startupRevealScheduled=YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.view layoutIfNeeded];
                [self revealStartupStatusRegion];
                self->_startupRevealScheduled=NO;
            });
        }
    }
}
// Two consecutive unclean iPad touch starts return the picker to iPadOS and show one notice.
- (void)presentTouchFallbackIfNeeded {
    if (_starting || _running || _sessionUsed) return;
    if (!AKTouchCrashGuardApplyFallback()) return;
    WKLog("ui", @"interface mode: two unclean iPad touch starts; back to iPadOS");
    [self render];
    [self presentMessage:WKLocalized(@"touch.fallback.title") message:WKLocalized(@"touch.fallback.message")];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self presentTouchFallbackIfNeeded];
    if (_resumeCheck) { [self resumeCheckIfVisible]; return; }
    // Once per launch, and not again. This used to run on every appearance, so
    // closing the add-on or the voice popup sent the launcher back for a full
    // manifest check and the home page sat busy again - every single time, for a
    // page the user had only looked at. The refresh button and Try again still ask
    // for a check on purpose, and that is now the only way to get a second one.
    if (_checkedThisLaunch || _busy || _sessionUsed || _starting) return;
    _checkedThisLaunch=YES;
    WKLog("ui", @"home: first appearance, checking the game files");
    [self refresh];
}
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; [self pauseCheck]; }
- (void)foreground:(NSNotification *)note {
    (void)note;
    WKLog("ui", @"home: back in front");
    _sawActive=YES;
    // Only unfinished work resumes. Returning from a popup after a completed
    // check still does not fetch manifests again, and never launches a guest.
    [self resumeCheckIfVisible];
}
- (void)inactive:(NSNotification *)note {
    (void)note;
    _sawActive=NO;
    // A notification or Control Centre must not cancel file verification.
    // A pending Play action, however, must not launch after the user leaves.
    _launchWhenReady=NO;
}
- (void)background:(NSNotification *)note { (void)note; _sawActive=NO; _readyUntil=0; [self pauseCheck]; }
// Whether this page may act as if the user is looking at it. A device answers that with
// applicationState; a fixture, which simctl keeps in an Inactive state for its whole life,
// answers with the notification it posts. Both are the same question, and the notification is
// the one the page already reacts to.
- (BOOL)inFront {
    return _sawActive || UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
}
- (void)releaseCheckIdleTimer {
    if (!_checkOwnsIdleTimer) return;
    UIApplication.sharedApplication.idleTimerDisabled=_previousIdleTimerDisabled;
    _checkOwnsIdleTimer=NO;
}
- (void)cancel {
    _readyUntil=0;
    [_client cancel]; _client=nil; _generation++; _busy=NO; _updating=NO; _launchWhenReady=NO;
    [self releaseCheckIdleTimer];
}
- (void)pauseCheck {
    if (!_busy) return;
    WKLog("wow", @"check paused: phase=%@ progress=%llu/%llu", _updatePhase?:@"plan", _updateDone, _updateTotal);
    [self cancel]; _resumeCheck=YES;
    [self render];
}
- (void)resumeCheckIfVisible {
    if (!_resumeCheck || _busy || _starting || _sessionUsed ||
        ![self inFront] ||
        !self.view.window || self.navigationController.topViewController!=self || self.presentedViewController) return;
    WKLog("wow", @"resuming interrupted check without launching the game");
    [self checkForUpdatesAndLaunch:NO];
}
- (void)setExecutionMode:(TKExecutionMode)mode { _executionMode=mode; if (self.isViewLoaded) [self render]; }
- (void)setSessionUsed:(BOOL)used { _sessionUsed=used; if (used) { _running=NO; [self cancel]; } if (self.isViewLoaded) [self render]; }
- (void)selectProduct:(NSDictionary *)product {
    if (_starting || _sessionUsed) return;
    if (![TKWoWProducts() containsObject:product]) return;
    _product=product;
    [NSUserDefaults.standardUserDefaults setObject:product[@"id"] forKey:@"WoWProduct"];
    [self refresh];
}
- (void)refresh {
    // Asked for on purpose: the refresh button, Try again, or a changed edition.
    // The check that happens by itself runs once per launch; see -viewDidAppear:.
    WKLog("wow", @"a check was asked for");
    [self checkForUpdatesAndLaunch:NO];
}
- (void)checkForUpdatesAndLaunch:(BOOL)launch { [self checkForUpdatesAndLaunch:launch install:NO]; }
- (void)checkForUpdatesAndLaunch:(BOOL)launch install:(BOOL)install {
    if (_starting || _sessionUsed) return;
    NSString *installKey=[@"WoWInstallRequested." stringByAppendingString:_product[@"id"]];
    NSString *repairKey=[@"WoWRepairRequested." stringByAppendingString:_product[@"id"]];
    if(install && _installation.state==TKWoWInstallationNeedsRepair)
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:repairKey];
    if(install)[NSUserDefaults.standardUserDefaults setBool:YES forKey:installKey];
    install=install || [NSUserDefaults.standardUserDefaults boolForKey:installKey];
    BOOL repair=[NSUserDefaults.standardUserDefaults boolForKey:repairKey];
    [self cancel]; _plan=nil; _installation=nil; _error=nil; _checkedAt=nil; _startupFailure=nil;
    _resumeCheck=NO; _launchWhenReady=launch;
    _previousIdleTimerDisabled=UIApplication.sharedApplication.idleTimerDisabled;
    _checkOwnsIdleTimer=YES; UIApplication.sharedApplication.idleTimerDisabled=YES;
    _updating=NO; _updateError=NO; _updatePhase=nil; _updateDone=0; _updateTotal=0;
    _client=[TKWoWClient new]; _busy=YES; [self render];
    WKLog("wow", @"checking %@ %@/%@ install=%d launch=%d", _product[@"id"], _region, _locale, install, launch);
    TKWoWClient *client=_client; NSUInteger generation=_generation;
    NSDictionary *product=_product; NSString *region=_region, *locale=_locale;
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("org.tolkara.wow-updates",DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue,^{
        [self->_library discover];
        NSError *error=nil;
        NSDictionary *plan=[client planForProduct:product[@"id"] region:region locale:locale error:&error];
        TKWoWInstallation *installation=plan?TKWoWInspectInstallation(self->_library,product,plan):nil;
        // Releases before CDN Servers existed can look current to the launcher
        // but crash before the first frame. Repair that one metadata file before
        // offering Play; no game content is downloaded or replaced.
        if(installation.state==TKWoWInstallationReady && installation.metadataNeedsRepair && installation.app) {
            NSString *directory=[self->_library workingDirectoryForApp:installation.app error:&error];
            NSString *root=directory?directory.stringByDeletingLastPathComponent:nil;
            TKWoWUpdater *updater=[[TKWoWUpdater alloc] initWithClient:client];
            if(root && [updater repairBuildInfoForPlan:plan root:root error:&error]) {
                [self->_library discover];
                installation=TKWoWInspectInstallation(self->_library,product,plan);
            }
        }
        // Migrate the existing receipt once, without reading any game payload.
        NSString *probeKey=@"WoWReceiptProbeGeneration1";
        if (installation.state==TKWoWInstallationReady && installation.app && !client.cancelled && ![NSUserDefaults.standardUserDefaults boolForKey:probeKey]) {
            NSString *work=[self->_library workingDirectoryForApp:installation.app error:NULL];
            NSString *root=work.stringByDeletingLastPathComponent;
            int lock=root?TKWoWAcquireUpdateLock(root,NULL):-1;
            if (lock>=0) {
                NSDictionary *stats=nil;
                @try { stats=TKWoWCASCUpgradeVerification([root stringByAppendingPathComponent:@"Data/data"]); }
                @finally { TKWoWReleaseUpdateLock(lock); }
                WKLog("wow", @"receipt total=%@ exact=%@ metadata=%@ generation=%@ staleCtime=%@", stats[@"total"],
                      stats[@"exact"], stats[@"metadata"], stats[@"supported"], stats[@"ctimeOnly"]);
                [NSUserDefaults.standardUserDefaults setBool:YES forKey:probeKey];
            }
        }
        BOOL updateAttempted=plan && (install || installation.state==TKWoWInstallationOutdated) && !client.cancelled;
        if(updateAttempted) {
            __block NSString *lastPhase=nil;
            __block NSTimeInterval lastProgressLog=0;
            // Verified payload throughput, not socket throughput: the updater reports the bytes it
            // has checked, so a cached or re-sent byte never raises the rate. The window belongs to
            // this attempt and is emptied by every other phase - a rate measured across a verify
            // pass or after a restart would describe a transfer that is not happening.
            __block TKDownloadWindow speedWindow={0};
            void (^progress)(NSString *,uint64_t,uint64_t)=^(NSString *phase,uint64_t done,uint64_t total) {
                NSTimeInterval now=NSDate.timeIntervalSinceReferenceDate;
                if(![lastPhase isEqual:phase] || now-lastProgressLog>=5) {
                    lastPhase=phase;lastProgressLog=now;
                    WKLog("wow", @"update progress: %@ %llu/%llu",phase,done,total);
                }
                double speed=-1;
                if ([phase isEqual:@"download"]) {
                    // A monotonic clock: NSDate jumps when the user changes it, and a rate computed
                    // across that jump is not a measurement of anything.
                    speed=TKDownloadWindowSpeedMBps(&speedWindow,NSProcessInfo.processInfo.systemUptime,done);
                } else {
                    speedWindow.count=0;
                }
                dispatch_async(dispatch_get_main_queue(),^{
                    if(generation!=self->_generation)return;
                    self->_downloadMBps=speed;
                    self->_plan=plan;self->_installation=installation;self->_updating=YES;
                    self->_updatePhase=phase;self->_updateDone=done;self->_updateTotal=total;[self render];
                });
            };
            progress(@"snapshot",0,0);
            NSString *directory=installation.app?[self->_library workingDirectoryForApp:installation.app error:&error]:nil;
            NSString *root=directory?directory.stringByDeletingLastPathComponent:
                [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:@"World of Warcraft"];
            TKWoWUpdater *updater=[[TKWoWUpdater alloc] initWithClient:client];
            updater.fullVerification=repair;
            if([updater updatePlan:plan root:root progress:progress error:&error]) {
                [self->_library discover];installation=TKWoWInspectInstallation(self->_library,product,plan);error=nil;
                // Editions without a bundled compatibility profile still need a
                // library entry after their first download. Register only the
                // original executable already verified by the install manifest.
                if(installation.state==TKWoWInstallationMissing) {
                    NSMutableArray *executables=[NSMutableArray new];
                    for(NSDictionary *file in plan[@"files"])if([file[@"path"] hasSuffix:@".app/Contents/MacOS/World of Warcraft"])
                        [executables addObject:[[root stringByAppendingPathComponent:product[@"folder"]] stringByAppendingPathComponent:file[@"path"]]];
                    if(executables.count==1 && [self->_library importExecutable:executables[0] copy:NO error:&error])
                        installation=TKWoWInspectInstallation(self->_library,product,plan);
                }
                if(installation.state==TKWoWInstallationReady) {
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:installKey];
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:repairKey];
                }
                else error=error?:installation.error?:TKWoWError(@"The downloaded installation could not be registered in the library.");
            }
            if(error)NSLog(@"[wow-update] Interrupted during %@: %@ (%@:%ld)",lastPhase?:@"preparation",
                error.localizedDescription,error.domain,(long)error.code);
            WKLog("wow", @"verification bytes read=%llu reused=%llu",updater.verificationBytesRead,updater.verificationBytesReused);
        }

        // Before the home page is exposed again: finish or roll back a restore
        // that a previous launch interrupted. This is the one place that runs
        // early enough to be ahead of the page, and it runs only for Forever.
        if(installation.state==TKWoWInstallationReady && installation.app &&
           [self->_product[@"id"] isEqual:TKForeverUIEdition]) {
            NSString *directory=[self->_library workingDirectoryForApp:installation.app error:NULL];
            if(directory && ![TKForeverUI recoverInterruptedRestoreInWorkingDirectory:directory error:NULL])
                NSLog(@"[wow-ui] an interrupted restore could not be resolved; the game files were left as they were");
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if (generation!=self->_generation) return;
            self->_plan=plan; self->_installation=installation; self->_error=error;
            [self releaseCheckIdleTimer];
            if (!error && !client.cancelled && installation.state==TKWoWInstallationReady && installation.app &&
                [self inFront] && [product isEqual:self->_product] && [region isEqual:self->_region] && [locale isEqual:self->_locale])
                self->_readyUntil=NSProcessInfo.processInfo.systemUptime+30;
            self->_checkedAt=plan?NSDate.date:nil; self->_busy=NO; self->_updating=NO; self->_updateError=updateAttempted && error; [self render];
            WKLog("wow", @"checked: state=%ld error=%@", (long)installation.state, error.localizedDescription ?: @"none");
            // Returning from the background or changing edition invalidates this request.
            if (launch && self->_launchWhenReady && [self inFront] &&
                !error && !client.cancelled && installation.state==TKWoWInstallationReady && installation.app && !self->_sessionUsed &&
                self.view.window && self.navigationController.topViewController==self) [self launchReadyApp:installation.app];
        });
    });
}
- (void)launchReadyApp:(TKApp *)app {
    if (_busy || _starting || _running || _sessionUsed || _browserSignInPresented || _addonProgress || ![self inFront]) return;
    if (TKAddonInstallQueue.shared.activeCount) { [self askAboutAddonsBeforeStarting:app]; return; }
    // The login sheet asked for the saved password: that start goes straight to the game, which
    // asks for a password itself, and the keyboard's key types the one kept on this device.
    BOOL savedPassword=_useSavedPassword && [app.profile isEqual:@"wow-forever"];
    _useSavedPassword=NO;
    if (!savedPassword && [NSUserDefaults.standardUserDefaults boolForKey:@"WoWBrowserLogin"] &&
        [app.profile isEqual:@"wow-forever"] && ![TKBattleNetSession isReady]) {
        if ([TKBattleNetBrowser hasKeptSession]) {
            WKLog("battle-login", @"Play requested: unlocking the kept sign-in");
            [self signInFromKeptSession];
            return;
        }
        WKLog("battle-login", @"Play requested: opening experimental sign-in");
        [self browserSignIn];
        return;
    }
    if (self.startApp) self.startApp(app);
}
- (void)primaryAction {
    // Starting and running own the button; nothing else may close or start.
    if (_starting || _running || _browserSignInPresented) return;
    // After a session the only useful action is to leave: this process cannot
    // start a second guest, and the user must be able to close it from here.
    if (_sessionUsed) { [self closeApp]; return; }
    if (_busy) return;
    if (_resumeCheck) { [self refresh]; return; }
    if (_startupFailure) { _startupFailure=nil; [self render]; }
    if (_error || !_plan) { [self refresh]; return; }
    if (_installation.state==TKWoWInstallationMissing || _installation.state==TKWoWInstallationNeedsRepair) {
        [self checkForUpdatesAndLaunch:NO install:YES];return;
    }
    if (_installation.state!=TKWoWInstallationReady) return;
    if (_executionMode==TKExecutionModeNone) return;
    // Reuse only this foreground check. Session and device authentication still run.
    if (_installation.app && _readyUntil>NSProcessInfo.processInfo.systemUptime &&
        self.view.window && self.navigationController.topViewController==self && [self inFront]) {
        WKLog("wow", @"Play using recent ready check");
        [self launchReadyApp:_installation.app];
        return;
    }
    [self checkForUpdatesAndLaunch:YES];
}
- (void)repairInstallation {
    if(_busy || _starting || _sessionUsed || !_installation.app)return;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:[@"WoWRepairRequested." stringByAppendingString:_product[@"id"]]];
    [self checkForUpdatesAndLaunch:NO install:YES];
}
- (void)configureButton:(UIButton *)button title:(NSString *)title filled:(BOOL)filled {
    UIButtonConfiguration *configuration=filled?UIButtonConfiguration.filledButtonConfiguration:UIButtonConfiguration.plainButtonConfiguration;
    configuration.title=title; configuration.cornerStyle=UIButtonConfigurationCornerStyleMedium;
    configuration.baseBackgroundColor=Gold(); configuration.baseForegroundColor=filled?[UIColor colorWithRed:0.08 green:0.065 blue:0.035 alpha:1]:Gold();
    configuration.contentInsets=NSDirectionalEdgeInsetsMake(filled?14:8,12,filled?14:8,12);
    button.configuration=configuration;
    [button setTitle:title forState:UIControlStateNormal];
}
// Disabled rows use one explicit grey rather than the system's dimming, so a
// starting page, a session page and an ended session all read the same.
- (void)stylePlainButton:(UIButton *)button {
    UIButtonConfiguration *configuration=button.configuration;
    configuration.baseForegroundColor=button.enabled?Gold():RowGrey();
    button.configuration=configuration;
}
- (void)stylePrimaryButton {
    UIButtonConfiguration *configuration=_primaryButton.configuration;
    BOOL enabled=_primaryButton.enabled;
    configuration.baseBackgroundColor=enabled?Gold():[UIColor colorWithWhite:0.28 alpha:1];
    configuration.baseForegroundColor=enabled?[UIColor colorWithRed:0.08 green:0.065 blue:0.035 alpha:1]:[UIColor colorWithWhite:0.62 alpha:1];
    _primaryButton.configuration=configuration;
}
// Every fixed word on the page, in the app's language, in one place. Called once when the
// page is built and again whenever the language changes: labels set in -viewDidLoad alone
// were the shape of bug that leaves half a page in the old language, and a language the
// user chose has to apply without a relaunch.
//
// The rows whose words change with the installation itself (the Game language row, the
// Play button, the status line) are not here: -render owns those, and every path that
// changes the language runs it.
- (void)localize {
    WKLocalization *localization=WKLocalization.shared;
    WKLog("language", @"home: drawing the page in %@ (%@)", localization.languageCode, localization.settingDisplayName);
    self.navigationItem.rightBarButtonItem.accessibilityLabel=WKLocalized(@"home.settings");
    self.navigationItem.backButtonTitle=WKLocalized(@"common.back");
    _refreshItem.accessibilityLabel=WKLocalized(@"home.refresh");
    _headings[@"wow.box.edition"].text=WKLocalized(@"home.box.edition").uppercaseString;
    _headings[@"wow.box.addons"].text=WKLocalized(@"home.box.addons").uppercaseString;
    _headings[@"wow.box.voice"].text=WKLocalized(@"home.box.voice").uppercaseString;
    _headings[@"wow.box.profile"].text=WKLocalized(@"home.box.profile").uppercaseString;
    _headings[@"wow.box.performance"].text=WKLocalized(@"home.box.performance").uppercaseString;
    _headings[@"wow.box.launcherManager"].text=WKLocalized(@"home.box.launcherManager").uppercaseString;
    [_gamepadRow applyTitle:WKLocalized(@"home.performance.gamepad")];
    [_batterySaverModeRow applyTitle:WKLocalized(@"home.performance.batterySaverMode")];
    _browserLoginButton.accessibilityLabel=WKLocalized(@"login.row");
    [_diagnosticsButton setTitle:WKLocalized(@"home.diagnostics") forState:UIControlStateNormal];
    _updatesLabel.text=WKLocalized(@"home.updates.note");
    // A VoiceOver reader is told the language of the words it is about to read, so a German
    // page is read with German pronunciation instead of an English voice over German text.
    self.view.accessibilityLanguage=localization.languageCode;
}
- (void)appLanguageChanged:(NSNotification *)note {
    (void)note;
    [self localize];
    [self render];
}
// The app's own language. The choice is English, German, or follow the iPad; the row above
// it is the *game's* language and is a different setting entirely, which the sheet says.
- (void)chooseAppLanguage {
    WKLocalization *localization=WKLocalization.shared;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"lang.title")
        message:WKLocalized(@"lang.message") preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *each in WKLocalization.choices) {
        WKAppLanguage language=each.integerValue;
        // The languages are named in themselves - a language is the one word a person
        // is most likely to recognise - and only the "follow the iPad" choice is translated.
        NSString *title=language==WKAppLanguageSystem
            ? [NSString stringWithFormat:@"%@ (%@)", WKLocalized(@"lang.system"), localization.resolvedLanguageName]
            : [WKLocalization nativeNameForLanguage:language];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            (void)action;
            [self applyAppLanguage:language];
        }]];
    }
    [self presentSheet:sheet anchor:_languageButton];
}
- (void)applyAppLanguage:(WKAppLanguage)language {
    WKLocalization *localization=WKLocalization.shared;
    if (localization.language==language) return;
    WKLog("language", @"the user chose %@", [WKLocalization storedValueForLanguage:language]);
    localization.language=language;      // persists, and posts; -appLanguageChanged: redraws
    // This runs inside the sheet's own action handler, so the sheet is dismissing as it does.
    // -presentSheet: waits for that; the log line says so when the wait is what happened.
    [self offerGermanGameLanguage];
}
// The first time the app is put into a language the game also speaks, offer to put the
// *game* into it too - rather than doing it silently, because the two settings cost
// different things: this one is a redraw, that one is a multi-gigabyte download. Once
// offered, never offered again; the Game language row is always there for a later change
// of mind.
- (void)offerGermanGameLanguage {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    WKAppLanguage appLanguage=WKLocalization.shared.resolvedLanguage;
    NSString *gameLocale=appLanguage==WKAppLanguageGerman?@"deDE":appLanguage==WKAppLanguageFrench?@"frFR":nil;
    if (!gameLocale) return;
    if ([_locale isEqual:gameLocale]) return;
    if ([defaults boolForKey:@"WolkaraForeverGameLanguageOfferShown"]) return;
    [defaults setBool:YES forKey:@"WolkaraForeverGameLanguageOfferShown"];
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"lang.confirm.title")
        message:WKLocalized(@"lang.confirm.message") preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"lang.confirm.yes") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [self setGameLocale:gameLocale];
        [self presentMessage:WKLocalized(@"lang.gameChanged.title") message:WKLocalized(@"lang.confirm.changed")];
    }]];
    // Declining is an answer, not a cancellation: the app language stays as chosen, and only
    // the download is left alone.
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"lang.confirm.no") style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet anchor:_languageButton];
}
- (void)render {
    if (!self.isViewLoaded) return;
    [self configureButton:_editionButton title:WKLocalizedFormat(@"home.edition.row",_product[@"name"]) filled:NO];
    _editionButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _editionButton.backgroundColor=[UIColor colorWithWhite:1 alpha:0.055]; _editionButton.layer.cornerRadius=10;
    // Region and locale in one row, in the shape the request asked for: a prefix a reader can
    // scan, then the two values. No centred dot and no bare "EU · English".
    [self configureButton:_preferencesButton title:WKLocalizedFormat(@"home.preferences.row",_region.uppercaseString,TKWoWLocaleName(_locale)) filled:NO];
    _preferencesButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    // The app's own language. It reads in the same shape as the row above so the two are
    // seen as the two settings they are, and it says which language is in use rather than
    // which of the three choices was made - the sheet says that.
    [self configureButton:_languageButton title:WKLocalizedFormat(@"lang.row",WKLocalization.shared.settingDisplayName) filled:NO];
    _languageButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    [self configureButton:_addonsButton title:_installation.app?WKLocalized(@"home.addons.install"):WKLocalized(@"home.addons.install.needsgame") filled:NO];
    _addonsButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _addonsButton.enabled=_installation.app && !_busy && !_starting && !_running && !_sessionUsed && !_addonProgress;
    // The recommendation row keeps its identifier and changes only its words and its
    // destination. It opens the Add-On Manager, which is where installing is explicit:
    // pressing this row never installs, disables, removes or updates anything by itself.
    // The recommendation row is no longer drawn on the front page: the Add-on Manager's own
    // Browse tab reaches it, and this card is for the rows a person actually uses day to day.
    // The control is still built and still wired, held off the card and out of sight, because
    // the route it opens is real and the page's own tests exercise it - the page simply does
    // not offer it here any more.
    [self configureButton:_macEverButton
        title:WKLocalized(@"home.addons.recommended.wolkaraRoue") filled:NO];
    _macEverButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _macEverButton.enabled=!_starting && !_running && !_sessionUsed;
    _macEverButton.hidden=YES;
    _macEverButton.accessibilityElementsHidden=YES;
    _macEverButton.userInteractionEnabled=NO;
    [self configureButton:_addonsDirectoryButton title:_installation.app?WKLocalized(@"home.addons.directory"):WKLocalized(@"home.addons.directory.needsgame") filled:NO];
    _addonsDirectoryButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _addonsDirectoryButton.enabled=_installation.app && !_busy && !_starting && !_running && !_sessionUsed;
    // Backup and Restore hold the whole add-on folder, so they need the same idle page the
    // rows above do - and Restore additionally waits for any other game-file operation, because
    // it replaces the folder.
    [self configureButton:_addonsBackupButton
        title:_installation.app?WKLocalized(@"home.addons.backup"):WKLocalized(@"home.addons.backup.needsgame") filled:NO];
    _addonsBackupButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _addonsBackupButton.enabled=[self addonFileActionAllowed];
    [self configureButton:_addonsRestoreButton
        title:_installation.app?WKLocalized(@"home.addons.restore"):WKLocalized(@"home.addons.restore.needsgame") filled:NO];
    _addonsRestoreButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _addonsRestoreButton.enabled=_addonsBackupButton.enabled;
    [self configureButton:_voiceButton title:WKLocalized(@"home.voice.keys") filled:NO];
    _voiceButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    // Available before the game is installed: it is a setting, not a game action.
    _voiceButton.enabled=!_busy && !_starting && !_running && !_sessionUsed;
    [self configureButton:_touchpadButton title:WKLocalized(@"home.touchpad.configuration") filled:NO];
    _touchpadButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _touchpadButton.enabled=_voiceButton.enabled;
    // The same mapping, exercised end to end: a box the transcript lands in, driven by the
    // button the user mapped, so dictation can be tried without starting the game.
    [self configureButton:_voiceTestButton title:WKLocalized(@"home.voice.test") filled:NO];
    _voiceTestButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _voiceTestButton.enabled=_voiceButton.enabled;
    [self configureButton:_permissionsButton title:WKLocalized(@"home.permissions") filled:NO];
    _permissionsButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    // Navigation to Settings is available whenever the page is usable; a
    // starting or ended session greys it with the rest so no gold text is left.
    _permissionsButton.enabled=!_starting && !_running && !_sessionUsed;
    // Performance & UI Manager. The Forever file rows need a ready Forever
    // installation - and the selected edition must be Forever, because they must
    // never read or write another edition's files - no download, start or
    // session, and no other UI operation in flight. The overlay is a
    // WolkaraForever runtime feature and follows the launcher's non-busy rule.
    NSString *foreverDirectory=[self foreverWorkingDirectory];
    BOOL foreverReady=foreverDirectory && !_busy && !_starting && !_running && !_sessionUsed && !_uiOperation;
    // The switch shows the launcher's own stored choice, not the client's file: the game
    // rewrites Config.wtf when it exits, so reading the row back from it lost the choice the
    // person had just made. An installation that enabled this before the key existed adopts
    // what its file already says, once.
    if (!_gamepadChangePending) {
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        if (foreverDirectory && [defaults objectForKey:TKForeverUIGamepadDefaultsKey]==nil &&
            [TKForeverUI gamepadEnabledInWorkingDirectory:foreverDirectory])
            [TKForeverUI setStoredGamepadUI:YES];
        _gamepadEnabled=foreverDirectory?[TKForeverUI storedGamepadUI]:NO;
    }
    for (UIButton *button in @[_backupButton,_resetButton,_restoreButton,_settingsFolderButton]) {
        button.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
        button.enabled=foreverReady;
    }
    [self configureButton:_backupButton title:WKLocalized(@"home.performance.backup") filled:NO];
    [self configureButton:_resetButton title:WKLocalized(@"home.performance.reset") filled:NO];
    [self configureButton:_restoreButton title:WKLocalized(@"home.performance.restore") filled:NO];
    [self configureButton:_settingsFolderButton title:WKLocalized(@"home.performance.settingsFolder") filled:NO];
    // The Launcher Manager's one row: which interface the guest runs. It is a setting, so it
    // follows the page's idle rule, and choosing a mode writes the one key the guest reads -
    // never a package, a file or an installation.
    [self configureButton:_interfaceModeButton
        title:WKLocalizedFormat(@"home.launcher.interfaceMode.row",
            InterfaceModeLabel(AKInterfaceModeName())) filled:NO];
    _interfaceModeButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _interfaceModeButton.enabled=!_busy && !_starting && !_running && !_sessionUsed;
    [self configureButton:_interfaceSetupButton
        title:WKLocalized(@"home.launcher.interfaceSetup.row") filled:NO];
    _interfaceSetupButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _interfaceSetupButton.enabled=_interfaceModeButton.enabled;
    // The other three rows of the same subject: make one, put one back, keep a copy. They are
    // separate rows because they are separate decisions - the sheet they used to share made a
    // person read eleven actions to find the four they came for.
    [self configureButton:_layoutCreateButton title:WKLocalized(@"home.launcher.layout.create") filled:NO];
    _layoutCreateButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _layoutCreateButton.enabled=_interfaceModeButton.enabled;
    [self configureButton:_layoutRestoreButton title:WKLocalized(@"home.launcher.layout.restore") filled:NO];
    _layoutRestoreButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _layoutRestoreButton.enabled=_interfaceModeButton.enabled;
    [self configureButton:_layoutBackupButton title:WKLocalized(@"home.launcher.layout.backup") filled:NO];
    _layoutBackupButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _layoutBackupButton.enabled=_interfaceModeButton.enabled;
    // Switches, not changing commands: the label is fixed and the control shows
    // the state.
    _gamepadRow.enabled=foreverReady;
    _gamepadRow.toggle.on=_gamepadEnabled;
    // The profile card. None of these rows read or write the game's files: they are Forever's
    // own render scale, which is why they are their own card beside the game-file tools.
    BOOL preferencesIdle=!_busy && !_starting && !_running && !_sessionUsed;
    NSString *deviceValue=[self deviceProfileIsThisDevice]
        ? WKLocalizedFormat(@"home.profile.automaticRow",[self deviceProfileName])
        : WKLocalizedFormat(@"home.profile.overrideRow",[self deviceProfileName]);
    [self configureButton:_deviceProfileButton title:WKLocalizedFormat(@"home.performance.deviceProfile",deviceValue) filled:NO];
    _deviceProfileButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _deviceProfileButton.enabled=preferencesIdle;
    [self configureButton:_renderProfileButton title:WKLocalizedFormat(@"home.performance.renderProfile",[self renderProfileDescription]) filled:NO];
    _renderProfileButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _renderProfileButton.enabled=preferencesIdle;
    // Battery Saver Mode is one switch, and the options behind it are a page of their own. The
    // page is never closed by the switch: the choices it holds are remembered either way. Both
    // follow the page's idle rule - a decision about how the next session is paced is not taken
    // while this one is starting or running.
    _batterySaverModeRow.enabled=preferencesIdle;
    _batterySaverModeRow.toggle.on=AKBatterySaverStoredEnabled();
    [self configureButton:_batterySaverButton
        title:WKLocalized(@"home.performance.batterySaverOptions") filled:NO];
    _batterySaverButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _batterySaverButton.enabled=preferencesIdle;
    _editionButton.enabled=!_busy && !_starting && !_running && !_sessionUsed;
    _preferencesButton.enabled=_editionButton.enabled;
    _languageButton.enabled=_editionButton.enabled;
    BOOL browserLoginAvailable=_editionButton.enabled && [_product[@"id"] isEqual:TKForeverUIEdition];
    BOOL browserLoginOn=[NSUserDefaults.standardUserDefaults boolForKey:@"WoWBrowserLogin"];
    // The row says whether the feature is on, and, when it is, whether a password is kept for it:
    // that is the one thing about this feature a person needs to see without opening the sheet.
    NSString *browserLoginState=!browserLoginOn ? @"login.status.off"
        : ([TKBattleNetSavedPassword hasSavedPassword] ? @"login.status.onSaved" : @"login.status.on");
    [self configureButton:_browserLoginButton title:WKLocalizedFormat(@"login.row",
        WKLocalized(browserLoginState)) filled:NO];
    _browserLoginButton.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeading;
    _browserLoginButton.enabled=browserLoginAvailable;
    self.navigationItem.rightBarButtonItem.enabled=!_updating && !_starting && !_running;
    _primaryButton.hidden=_starting || _running;
    _updatesLabel.hidden=_starting || _running;
    _progressBar.hidden=!_updating || !_updateTotal;
    _progressBar.progress=_updateTotal?(float)((double)_updateDone/_updateTotal):0;
    NSString *title=nil, *detail=nil, *action=nil;
    BOOL enabled=NO;
    if (_running) {
        title=WKLocalized(@"home.status.running");
        detail=WKLocalized(@"home.status.running.detail");
        action=WKLocalized(@"home.status.running");
    } else if (_starting) {
        title=WKLocalized(@"home.status.starting");
        detail=_detailLabel.text.length?_detailLabel.text:WKLocalized(@"home.status.starting.detail");
        action=WKLocalized(@"home.status.starting");
    } else if (_startupFailure) {
        title=WKLocalized(@"home.status.failed");
        if (_sessionUsed) {
            detail=WKLocalized(@"home.status.failed.session");
            action=WKLocalized(@"home.action.close"); enabled=YES;
        } else {
            detail=WKLocalized(@"home.status.failed.retry");
            action=WKLocalized(@"home.action.retry"); enabled=YES;
        }
    } else if (_sessionUsed) {
        title=WKLocalized(@"home.status.closed");
        detail=WKLocalized(@"home.status.closed.detail");
        action=WKLocalized(@"home.action.close"); enabled=YES;
    } else if (_resumeCheck) {
        title=WKLocalized(@"home.status.paused");
        detail=WKLocalized(@"home.status.paused.detail");
        action=WKLocalized(@"home.action.retry"); enabled=YES;

    } else if (_busy && _updating) {
        title=WKLocalized(@"home.status.updating");
        // The updater reports these phase names and they stay English: they are log keys,
        // matched in the device matrix, and only the words beside them are translated.
        NSDictionary *phases=@{@"snapshot":WKLocalized(@"home.phase.snapshot"),
            @"manifests":WKLocalized(@"home.phase.manifests"),
            @"verify":WKLocalized(@"home.phase.verify"),
            @"reuse":WKLocalized(@"home.phase.reuse"),
            @"indices":WKLocalized(@"home.phase.indices"),
            @"download":WKLocalized(@"home.phase.download"),
            @"files":WKLocalized(@"home.phase.files"),
            @"activate":WKLocalized(@"home.phase.activate"),
            @"complete":WKLocalized(@"home.phase.complete")};
        detail=phases[_updatePhase]?:WKLocalized(@"home.phase.preparing");
        if(_updateTotal) {
            // Counts and the clock are written with the app language's own separators, so a German
            // page writes 1.234 where the English one writes 1,234. Byte counts come from
            // NSByteCountFormatter, whose units ("MB", "GB") are the same word in both of the
            // languages this app ships; it takes no locale, so only they follow the system.
            NSByteCountFormatter *bytes=[NSByteCountFormatter new];
            bytes.countStyle=NSByteCountFormatterCountStyleFile;
            BOOL counted=[_updatePhase isEqual:@"verify"] || [_updatePhase isEqual:@"download"];
            NSNumberFormatter *number=[NSNumberFormatter new];
            number.locale=WKLocalization.shared.locale; number.numberStyle=NSNumberFormatterDecimalStyle;
            NSString *done=counted?[bytes stringFromByteCount:(int64_t)_updateDone]
                :[number stringFromNumber:@(_updateDone)];
            NSString *total=counted?[bytes stringFromByteCount:(int64_t)_updateTotal]
                :[number stringFromNumber:@(_updateTotal)];
            detail=[detail stringByAppendingFormat:@" · %@ / %@",done,total];
            // The speed and the estimate are additive: they follow the byte counts only while data
            // is being downloaded, and only when each of them is a measurement rather than a guess.
            // Every other phase, an unknown rate, a stalled rate and an estimate past a day write
            // nothing at all, so the line a user already knows is unchanged.
            if ([_updatePhase isEqual:@"download"]) {
                NSLocale *locale=number.locale;
                NSString *speed=TKDownloadSpeedText(_downloadMBps,locale);
                NSString *remaining=speed?TKDownloadRemainingText(_downloadMBps,_updateDone,_updateTotal,
                    locale,WKLocalized(@"home.download.remaining")):nil;
                if (speed.length) detail=[detail stringByAppendingFormat:@" · %@",speed];
                if (remaining.length) detail=[detail stringByAppendingFormat:@" · %@",remaining];
            }
        }
        action=WKLocalized(@"home.action.updating");
    } else if (_busy) {
        title=WKLocalized(@"home.status.checking");
        detail=WKLocalized(@"home.status.checking.detail");
        action=WKLocalized(@"home.action.checking");
    } else if (_error || !_plan) {
        title=_updateError?WKLocalized(@"home.status.updateInterrupted"):WKLocalized(@"home.status.checkFailed");
        detail=_updateError?WKLocalized(@"home.status.updateInterrupted.detail"):WKLocalized(@"home.status.checkFailed.detail");
        action=WKLocalized(@"home.action.retry"); enabled=YES;
    } else {
        switch (_installation.state) {
        case TKWoWInstallationMissing:
            title=WKLocalized(@"home.status.missing");
            detail=WKLocalized(@"home.status.missing.detail");
            action=WKLocalized(@"home.action.install"); enabled=YES; break;
        case TKWoWInstallationOutdated:
            title=_installation.localeNeedsUpdate?WKLocalized(@"home.status.localeUpdate"):WKLocalized(@"home.status.outdated");
            detail=_installation.localeNeedsUpdate?WKLocalized(@"home.status.localeUpdate.detail"):WKLocalized(@"home.status.outdated.detail");
            action=WKLocalized(@"home.action.update"); break;
        case TKWoWInstallationNeedsRepair:
            title=WKLocalized(@"home.status.repair");
            detail=WKLocalized(@"home.status.repair.detail");
            action=WKLocalized(@"home.action.repair"); enabled=YES; break;
        case TKWoWInstallationReady:
            title=WKLocalized(@"home.status.ready");
            detail=WKLocalized(@"home.status.ready.detail");
            action=_executionMode==TKExecutionModeNone?WKLocalized(@"home.action.startupUnavailable"):WKLocalized(@"home.action.play");
            enabled=_executionMode!=TKExecutionModeNone; break;
        }
    }
    _stateLabel.text=title; _detailLabel.text=detail;
    [self configureButton:_primaryButton title:action filled:YES]; _primaryButton.enabled=enabled && !_addonProgress;
    _refreshItem.enabled=!_busy && !_sessionUsed && !_starting && !_running;
    for (UIButton *button in @[_editionButton,_preferencesButton,_addonsButton,_macEverButton,_addonsDirectoryButton,
                                _addonsBackupButton,_addonsRestoreButton,
                                _permissionsButton,_voiceButton,_voiceTestButton,_touchpadButton,_backupButton,_resetButton,
                                _restoreButton,_settingsFolderButton,_interfaceModeButton,
                                _batterySaverButton,
                                _layoutCreateButton,_interfaceSetupButton,_layoutRestoreButton,_layoutBackupButton])
        [self stylePlainButton:button];
    [self showAddonProgress];
    [self stylePrimaryButton];
    _diagnosticsButton.tintColor=_diagnosticsButton.enabled?Gold():RowGrey();
    if (_busy) [_activity startAnimating]; else [_activity stopAnimating];
    if (_checkedAt) {
        // The time is written the way the chosen language writes it, not the way the iPad is
        // set to: a German page with an English clock reads as two apps.
        NSDateFormatter *clock=[NSDateFormatter new];
        clock.locale=WKLocalization.shared.locale;
        clock.dateStyle=NSDateFormatterNoStyle; clock.timeStyle=NSDateFormatterShortStyle;
        NSString *time=[clock stringFromDate:_checkedAt];
        NSString *available=_plan[@"version"][@"VersionsName"];
        _versionLabel.text=[_installation.installedVersion isEqual:available]?
            WKLocalizedFormat(@"home.version.upToDate",available,time):
            WKLocalizedFormat(@"home.version.compare",_installation.installedVersion?:@"—",available);
    } else _versionLabel.text=nil;
    _versionLabel.hidden=!_versionLabel.text.length;
}
// The launcher's own pages open over it rather than being pushed away to. The
// columns behind stay where they are, closing one puts the user back on the page
// they left instead of animating them through a stack, and nothing about the home
// page has to be rebuilt for having visited a setting - which is also why the
// game files are not re-read when one closes. See -viewDidAppear:.
- (void)presentPage:(UIViewController *)page {
    UINavigationController *frame=[[UINavigationController alloc] initWithRootViewController:page];
    frame.modalPresentationStyle=UIModalPresentationPageSheet;
    frame.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    frame.navigationBar.tintColor=WKGold();
    WKLog("ui", @"opening %@ over the home page", NSStringFromClass(page.class));
    WKPresentWhenFree(self, ^{ [self presentViewController:frame animated:YES completion:nil]; });
}
- (void)presentSheet:(UIAlertController *)sheet anchor:(UIView *)anchor {
    // A sheet that brings its own way out keeps it: two cancel actions is a UIKit warning
    // and one that reads differently in two languages is a bug.
    BOOL cancellable=YES;
    for (UIAlertAction *action in sheet.actions) if (action.style==UIAlertActionStyleCancel) cancellable=NO;
    if (cancellable)
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.cancel") style:UIAlertActionStyleCancel handler:nil]];
    WKPresentWhenFree(self, ^{
        if (anchor) { sheet.popoverPresentationController.sourceView=anchor; sheet.popoverPresentationController.sourceRect=anchor.bounds; }
        else sheet.popoverPresentationController.barButtonItem=self.navigationItem.rightBarButtonItem;
        [self presentViewController:sheet animated:YES completion:nil];
    });
}
- (void)chooseEdition {
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.edition.title") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *product in TKWoWProducts()) [sheet addAction:[UIAlertAction actionWithTitle:product[@"name"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action; [self selectProduct:product];
    }]];
    [self presentSheet:sheet anchor:_editionButton];
}
// The game's download language, through the one writer. The app's language is a different
// setting and lives on its own row; both routes that change the game's language - this
// picker and the offer that follows the first German selection - come through here, so the
// validated locale writer and the update gate are the same in both.
- (void)setGameLocale:(NSString *)value {
    NSString *directory=[self foreverWorkingDirectory];
    if (directory) {
        NSError *error=nil;
        if (![TKForeverUI setLocale:value inWorkingDirectory:directory error:&error]) {
            WKLog("ui", @"language: unable to update Forever locale: %@", error.localizedDescription?:@"unknown reason");
            return;
        }
    }
    _locale=value;
    [NSUserDefaults.standardUserDefaults setObject:value forKey:@"WoWLocale"];
    [self refresh];
}
- (void)setGameRegion:(NSString *)value {
    NSString *directory=[self foreverWorkingDirectory];
    if (directory) {
        NSError *error=nil;
        if (![TKForeverUI setRegion:value inWorkingDirectory:directory error:&error]) {
            WKLog("ui", @"region: unable to update Forever portal: %@", error.localizedDescription?:@"unknown reason");
            return;
        }
    }
    _region=value;
    [NSUserDefaults.standardUserDefaults setObject:value forKey:@"WoWRegion"];
    [self refresh];
}
- (void)choosePreference:(BOOL)region {
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:region?WKLocalized(@"home.preferences.region"):WKLocalized(@"home.preferences.downloadLanguage") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *values=region?@[@"eu",@"us",@"kr",@"tw",@"cn"]:@[@"enUS",@"frFR",@"esES",@"deDE",@"zhCN"];
    for (NSString *value in values) [sheet addAction:[UIAlertAction actionWithTitle:region?TKWoWRegionName(value):TKWoWLocaleName(value) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        if (region) [self setGameRegion:value];
        else [self setGameLocale:value];
    }]];
    [self presentSheet:sheet anchor:_preferencesButton];
}
- (void)preferences {
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.preferences.title")
        message:WKLocalized(@"home.preferences.message") preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.preferences.region") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { (void)a; [self choosePreference:YES]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.preferences.language") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { (void)a; [self choosePreference:NO]; }]];
    [self presentSheet:sheet anchor:_preferencesButton];
}
- (BOOL)browserLoginAllowed {
    return !_busy && !_starting && !_running && !_sessionUsed && !_browserSignInPresented &&
        [_product[@"id"] isEqual:TKForeverUIEdition];
}
- (void)clearBrowserLoginDataWithMessage:(BOOL)message {
    if (_browserSignInPresented) return;
    _browserSignInPresented=YES;
    // Everything this feature kept goes: the browser session, any pending launch ticket, and the
    // saved password - it is part of the same feature, not a general keyboard setting.
    [TKBattleNetSavedPassword forget];
    [TKBattleNetSession setGameAccount:nil];
    [TKBattleNetBrowser clearSavedSignInWithCompletion:^{
        self->_browserSignInPresented=NO;
        [self render];
        if (message) [self presentMessage:WKLocalized(@"login.cleared.title") message:WKLocalized(@"login.cleared.message")];
    }];
}
- (void)enableBrowserLogin {
    UIAlertController *warning=[UIAlertController alertControllerWithTitle:WKLocalized(@"login.enable.title")
        message:WKLocalized(@"login.enable.message") preferredStyle:UIAlertControllerStyleAlert];
    [warning addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.cancel") style:UIAlertActionStyleCancel handler:nil]];
    [warning addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.enable.confirm") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WoWBrowserLogin"];
        WKLog("battle-login", @"experimental login enabled");
        // The keyboard's saved-password key belongs to this feature, so it may be offered from now
        // on. The keyboard is a library this layer does not link; it is told by name.
        [TKBattleNetSavedPassword postAvailability];
        [self render];
    }]];
    [self presentSheet:warning anchor:_browserLoginButton];
}
- (void)signInWithSavedPassword {
    if (![self browserLoginAllowed] || ![TKBattleNetSavedPassword hasSavedPassword] ||
        _installation.state!=TKWoWInstallationReady) return;
    WKLog("battle-login", @"signing in from the saved password");
    // This start is the saved password's, not a ticket's: a result left over from an earlier
    // attempt must not take the game to a different account.
    [TKBattleNetSession clear];
    _useSavedPassword=YES;
    [self primaryAction];
}
- (void)forgetSavedPassword {
    [TKBattleNetSavedPassword forget];
    [self render];
    [self presentMessage:WKLocalized(@"login.savedPassword.forgotten.title")
                 message:WKLocalized(@"login.savedPassword.forgotten.message")];
}
- (void)browserLoginSettings {
    if (![self browserLoginAllowed]) return;
    BOOL enabled=[NSUserDefaults.standardUserDefaults boolForKey:@"WoWBrowserLogin"];
    BOOL saved=enabled && [TKBattleNetSavedPassword hasSavedPassword];
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"login.title")
        message:WKLocalized(@"login.explanation") preferredStyle:UIAlertControllerStyleActionSheet];
    if (saved) {
        // The saved password is this feature's other way in: the game starts and the keyboard's key
        // signs in at the game's own password field, so no browser and no launch ticket is used.
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.savedPassword.signIn")
            style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [self signInWithSavedPassword];
        }]];
    }
    if (enabled) {
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.disable") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"WoWBrowserLogin"];
            WKLog("battle-login", @"experimental login disabled");
            // The password and the kept session were kept for this feature; they go with it.
            [TKBattleNetSavedPassword forget];
            [TKBattleNetBrowser setStaySignedIn:NO completion:^{}];
            [self clearBrowserLoginDataWithMessage:YES];
        }]];
    } else {
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.enable") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [self enableBrowserLogin];
        }]];
    }
    if (enabled) {
        BOOL stay=[TKBattleNetBrowser staySignedIn];
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(stay ? @"login.stay.turnOff" : @"login.stay.turnOn")
            style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            if (stay) [self turnOffStaySignedIn]; else [self confirmStaySignedIn];
        }]];
        NSString *account=[TKBattleNetSession gameAccount];
        if (account || [self gameAccounts].count>1)
            [sheet addAction:[UIAlertAction actionWithTitle:WKLocalizedFormat(@"login.account.row", account ?: WKLocalized(@"login.account.ask"))
                style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                [self chooseGameAccount];
            }]];
    }
    if (saved) {
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.savedPassword.forget")
            style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            [self forgetSavedPassword];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        [self clearBrowserLoginDataWithMessage:YES];
    }]];
    [self presentSheet:sheet anchor:_browserLoginButton];
}
- (NSArray<NSString *> *)gameAccounts {
    TKApp *app=_installation.app;
    NSString *directory=app ? [_library workingDirectoryForApp:app error:nil] : nil;
    return directory ? [TKForeverUI gameAccountsInWorkingDirectory:directory] : @[];
}
- (void)chooseGameAccount {
    NSString *current=[TKBattleNetSession gameAccount];
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"login.account.title")
        message:WKLocalized(@"login.account.message") preferredStyle:UIAlertControllerStyleActionSheet];
    void (^add)(NSString *, NSString *)=^(NSString *title, NSString *account) {
        BOOL selected=account ? [account isEqual:current] : !current;
        [sheet addAction:[UIAlertAction actionWithTitle:selected ? [@"✓ " stringByAppendingString:title] : title
            style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [TKBattleNetSession setGameAccount:account];
        }]];
    };
    add(WKLocalized(@"login.account.ask"), nil);
    for (NSString *account in [self gameAccounts]) add(account, account);
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet anchor:_browserLoginButton];
}
- (void)confirmStaySignedIn {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:WKLocalized(@"login.stay.title")
        message:WKLocalized(@"login.stay.message") preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"login.stay.confirm") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if (![self browserLoginAllowed]) return;
        [TKBattleNetBrowser setStaySignedIn:YES completion:^{ [self render]; }];
    }]];
    [self presentSheet:alert anchor:_browserLoginButton];
}
- (void)turnOffStaySignedIn {
    if (![self browserLoginAllowed]) return;
    _browserSignInPresented=YES;
    [self render];
    [TKBattleNetBrowser setStaySignedIn:NO completion:^{
        self->_browserSignInPresented=NO;
        [self render];
        [self presentMessage:WKLocalized(@"login.stay.off.title") message:WKLocalized(@"login.stay.off.message")];
    }];
}
// Every Play with a kept session asks for Face ID (or the passcode) first. Without it the game is
// not started: the kept session is only ever used by the person who can unlock this device.
- (void)signInFromKeptSession {
    if (self.presentedViewController || ![self browserLoginAllowed] ||
        _installation.state!=TKWoWInstallationReady || ![_installation.app.profile isEqual:@"wow-forever"]) return;
    _browserSignInPresented=YES;
    [self render];
    NSUInteger generation=_generation;
    LAContext *context=[LAContext new];
    __weak typeof(self) weakSelf=self;
    [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:WKLocalized(@"login.stay.reason")
        reply:^(BOOL success, __unused NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self) return;
            if (!success) {
                self->_browserSignInPresented=NO;
                WKLog("battle-login", @"kept sign-in not unlocked: game not started");
                [self render];
                return;
            }
            WKLog("battle-login", @"kept sign-in unlocked");
            // The Face ID sheet makes the app inactive, and its answer can arrive before the app is
            // active again: wait for that, rather than reading "not in front" as a reason to stop.
            [self afterBecomingActive:^{
                self->_browserSignInPresented=NO;
                if (generation!=self->_generation || !self.view.window ||
                    self.navigationController.topViewController!=self) {
                    WKLog("battle-login", @"kept sign-in not used: the home page changed meanwhile");
                    [self render];
                    return;
                }
                [self silentSignIn];
            }];
        });
    }];
}
// Runs once the app is active again, or after ten seconds if it never becomes active.
- (void)afterBecomingActive:(void (^)(void))block {
    if (UIApplication.sharedApplication.applicationState==UIApplicationStateActive) { block(); return; }
    __block id observer=nil;
    __block BOOL done=NO;
    void (^once)(void)=^{
        if (done) return;
        done=YES;
        if (observer) [NSNotificationCenter.defaultCenter removeObserver:observer];
        observer=nil;
        block();
    };
    observer=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        // The page's own became-active handling runs first, so its state is current.
        dispatch_async(dispatch_get_main_queue(), once);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10*NSEC_PER_SEC), dispatch_get_main_queue(), once);
}
- (void)silentSignIn {
    if (self.presentedViewController || ![self browserLoginAllowed] ||
        _installation.state!=TKWoWInstallationReady || ![_installation.app.profile isEqual:@"wow-forever"]) {
        WKLog("battle-login", @"kept sign-in not used: the launcher is busy or not ready");
        [self render];
        return;
    }
    WKLog("battle-login", @"asking the kept session for a launch ticket");
    _browserSignInPresented=YES;
    [TKBattleNetSession clear];
    NSUInteger generation=_generation;
    TKBattleNetBrowser *browser=[[TKBattleNetBrowser alloc] initWithRegion:_region locale:_locale silent:YES];
    __weak typeof(self) weakSelf=self;
    browser.completion=^(BOOL received) {
        typeof(self) self=weakSelf;
        if (!self) return;
        self->_browserSignInPresented=NO;
        if (generation!=self->_generation || ![self inFront] || !self.view.window ||
            self.navigationController.topViewController!=self) {
            [TKBattleNetSession clear];
            WKLog("battle-login", @"kept sign-in result not used: the app or page changed meanwhile");
            [self render];
            return;
        }
        if (received) { [self primaryAction]; return; }
        // Battle.net ended the session or asked for something: the normal, visible sign-in.
        WKLog("battle-login", @"kept sign-in gave no result: opening experimental sign-in");
        [self browserSignIn];
    };
    // Never shown: the page loads off screen, and only a ticket from it is used.
    [self addChildViewController:browser];
    browser.view.frame=CGRectMake(0, 0, 1, 1);
    browser.view.alpha=0;
    browser.view.userInteractionEnabled=NO;
    browser.view.accessibilityElementsHidden=YES;
    [self.view addSubview:browser.view];
    [browser didMoveToParentViewController:self];
}
- (void)browserSignIn {
    if (self.presentedViewController || ![self browserLoginAllowed] ||
        _installation.state!=TKWoWInstallationReady || ![_installation.app.profile isEqual:@"wow-forever"]) return;
    _browserSignInPresented=YES;
    WKLog("battle-login", @"presenting sign-in browser");
    [TKBattleNetSession clear];
    NSUInteger generation=_generation;
    TKBattleNetBrowser *browser=[[TKBattleNetBrowser alloc] initWithRegion:_region locale:_locale];
    __weak typeof(self) weakSelf=self;
    browser.completion=^(BOOL received) {
        typeof(self) self=weakSelf;
        if (!self) return;
        self->_browserSignInPresented=NO;
        if (received && generation==self->_generation && [self inFront] && self.view.window &&
            self.navigationController.topViewController==self) [self primaryAction];
        else [TKBattleNetSession clear];
    };
    UINavigationController *navigation=[[UINavigationController alloc] initWithRootViewController:browser];
    navigation.modalInPresentation=YES;
    WKPresentWhenFree(self, ^{ [self presentViewController:navigation animated:YES completion:nil]; });
}
- (UIAlertController *)settingsSheet {
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.settings.title")
        message:WKLocalized(@"home.settings.message") preferredStyle:UIAlertControllerStyleActionSheet];
    if(!_busy && !_starting && !_sessionUsed && _installation.app) {
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.settings.repair") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a; [self repairInstallation];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.settings.diagnostics") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a; [self diagnostics];
    }]];
    BOOL networkHealth=[NSUserDefaults.standardUserDefaults boolForKey:@"WolkaraForever.NetworkHealth.NextLaunch"];
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(networkHealth?@"home.settings.networkHealthOff":@"home.settings.networkHealthOn") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        [defaults setBool:!networkHealth forKey:@"WolkaraForever.NetworkHealth.NextLaunch"];
        // The arming is a decision about the next launch, and the counters it records only exist
        // during that session: without this line, "I asked for a health run" and "the run
        // recorded nothing" look the same afterwards.
        WKLog("network", @"health counters %@ for the next launch", networkHealth?@"disarmed":@"armed");
        if(!networkHealth) [self presentMessage:WKLocalized(@"home.settings.networkHealth.title") message:WKLocalized(@"home.settings.networkHealth.message")];
    }]];
    // Diagnostics live on their own page. A development switch at the Settings root was one tap
    // from a sheet that also offers Repair; the page says what is recorded, what it costs while
    // it is off, how long it is kept, and where it can be read.
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.settings.addonDiagnostics") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a; [self addonDiagnostics];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.settings.about") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a; [self about];
    }]];
    if (_startupFailure || _error || _installation.error) [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.settings.technical") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        // The raw reason, in whatever language the layer produced it: it is detail, and it matches
        // the log line beside it. The title is ours and is translated.
        [self presentMessage:WKLocalized(@"home.settings.details.title")
                     message:self->_startupFailure?:(self->_error?:self->_installation.error).localizedDescription];
    }]];
    return sheet;
}
- (void)settings {
    [self presentSheet:[self settingsSheet] anchor:nil];
}
// The diagnostics switches, on a page of their own. The add-on switch is read and written by the
// hub log itself; the input switch is the controller inspector's, and the page calls back here
// because the inspector and the input router belong to adapters this page does not import.
- (void)addonDiagnostics {
    TKAddonDiagnosticsViewController *page=[[TKAddonDiagnosticsViewController alloc]
        initWithInputDiagnosticsOn:AKControllerInspector.shared.diagnosticsEnabled];
    __weak typeof(self) weakSelf=self;
    page.inputDiagnosticsChanged=^(BOOL enabled) {
        typeof(self) self=weakSelf; if(!self) return;
        AKControllerInspector.shared.diagnosticsEnabled=enabled;
        WKLog("ui", @"input diagnostics: %@", enabled?@"on":@"off");
        [AKInputRouter.shared refreshInterest];
        [AKControllerInspector.shared showPanel:enabled];
    };
    [self presentPage:page];
}
// Everything about dictation lives on its own screen: the button, the mode, its
// test page, and what happens to the words afterwards.
- (void)manageVoice {
    [self presentPage:[AKVoiceViewController new]];
}
// The same settings, exercised: a box the transcript lands in, driven by the button the user
// mapped, so it can be tried without starting the game.
- (void)testVoice {
    [self presentPage:[AKVoiceTestViewController new]];
}
- (void)configureTouchpad {
    [self presentPage:[AKControllerTouchpadViewController new]];
}

// This app's own page in Settings: the Microphone and Speech Recognition switches for WolkaraForever.
//
// iOS gives an app no way to grant, reset or re-prompt for its own privacy permission - the decision
// belongs to the person using the device. This project has been bitten by exactly that: tccd answers
// "allowed" and then fails to issue the microphone sandbox extension to the installed binary, so audio
// never arrives while the permission reads granted. The one supported remedy is the person changing it
// in Settings, so the launcher takes them to that exact page instead of describing where it is.
- (void)openPermissions {
    NSURL *url=[NSURL URLWithString:UIApplicationOpenSettingsURLString];
    if(!url) { WKLog("host", @"permissions: this system has no app settings page"); return; }
    if(self.openAppSettingsURL) { self.openAppSettingsURL(url); return; }
    UIApplication *app=UIApplication.sharedApplication;
    if(![app canOpenURL:url]) {
        WKLog("host", @"permissions: this system will not open the app's settings page");
        return;
    }
    [app openURL:url options:@{} completionHandler:^(BOOL opened) {
        WKLog("host", @"permissions: opened this app's settings page: %@", opened?@"yes":@"no");
    }];
}

// The game's add-on folder, in the file browser. The picker is the documented way
// to start Files at a directory; an alert with a path would be a worse answer to
// the same request, because the user came here to put files in it.
- (void)openAddonDirectory {
    NSError *error=nil;
    NSString *addons=[self addOnsDirectoryWithError:&error];
    if (!addons) { [self presentAddonsUnavailable:error]; return; }
    // The game makes this folder on its first run. Until then there is nothing to
    // open, so make it rather than refuse.
    NSFileManager *files=NSFileManager.defaultManager;
    if (![files fileExistsAtPath:addons]) {
        [files createDirectoryAtPath:addons withIntermediateDirectories:YES attributes:nil error:&error];
        if (![files fileExistsAtPath:addons]) { [self presentAddonsUnavailable:error]; return; }
    }
    NSURL *folder=[NSURL fileURLWithPath:addons isDirectory:YES];
    if (self.openAddonDirectoryURL) { self.openAddonDirectoryURL(folder); return; }
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeFolder]];
    picker.directoryURL=folder;
    picker.allowsMultipleSelection=NO;
    picker.delegate=self;
    [self presentViewController:picker animated:YES completion:nil];
}
// Two pickers come through here. The add-on folder has nothing to take from it:
// it was opened so the user can put files in it with the browser's own
// controls. The restore picker's choice is the snapshot to bring back, and only
// a ZIP inside WTF/Backups is accepted - the archive checks the rest.
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (_layoutImportPending) {
        _layoutImportPending=NO;
        if (urls.count) [self applyInterfaceSetupFromURL:urls.firstObject];
        return;
    }
    NSString *backups=_backupsDirectory;
    _backupsDirectory=nil;
    // Only the restore picker resumes a restore. Checking the picker's own
    // directory as well means a stale flag can never turn an add-on folder
    // selection into one.
    if (!backups || !urls.count || ![controller.directoryURL.path isEqual:backups]) return;
    NSURL *url=urls.firstObject;
    NSString *root=[backups stringByResolvingSymlinksInPath].stringByStandardizingPath;
    NSString *path=[url.path stringByResolvingSymlinksInPath].stringByStandardizingPath;
    NSString *name=url.lastPathComponent;
    if (![path hasPrefix:[root stringByAppendingString:@"/"]] || ![name.lowercaseString hasSuffix:@".zip"]) {
        [self presentMessage:WKLocalized(@"home.restore.notBackup.title") message:WKLocalized(@"home.restore.notBackup.message")];
        return;
    }
    [self restoreBackupNamed:name];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    _layoutImportPending=NO;
    _backupsDirectory=nil;
}
#pragma mark - Forever UI file operations

// The working directory of the inspected Forever installation, or nil when the
// selected edition is not Forever or is not ready. These rows are about Forever
// only: another edition's files are never read or written by them.
- (nullable NSString *)foreverWorkingDirectory {
    if (![_product[@"id"] isEqualToString:TKForeverUIEdition]) return nil;
    if (_installation.state!=TKWoWInstallationReady || !_installation.app) return nil;
    return [_library workingDirectoryForApp:_installation.app error:NULL];
}
- (BOOL)foreverActionAllowed {
    return [self foreverWorkingDirectory]!=nil && !_busy && !_starting && !_sessionUsed && !_uiOperation;
}
- (void)presentMessage:(NSString *)title message:(nullable NSString *)message {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.ok") style:UIAlertActionStyleDefault handler:nil]];
    WKPresentWhenFree(self, ^{ [self presentViewController:alert animated:YES completion:nil]; });
}
// A snapshot of the complete Forever UI. It is an explicit user action here, and
// it is also the rollback point the two destructive rows make for themselves.
- (void)backupUI {
    if (![self foreverActionAllowed]) return;
    NSString *directory=[self foreverWorkingDirectory];
    if (!directory) return;
    WKLog("ui", @"backup: starting");
    _uiOperation=YES; [self render];
    __weak TKWoWViewController *weakSelf=self;
    dispatch_async(TKForeverUIQueue(), ^{
        NSError *error=nil;
        NSString *name=[TKForeverUI createUIBackupInWorkingDirectory:directory edition:TKForeverUIEdition error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            TKWoWViewController *self=weakSelf; if(!self) return;
            self->_uiOperation=NO; [self render];
            if (name) {
                WKLog("ui", @"backup: wrote a snapshot");
                [self presentMessage:WKLocalized(@"home.backup.done.title") message:WKLocalizedFormat(@"home.backup.done.message",name)];
            } else {
                WKLog("ui", @"backup: failed: %@", error.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.backup.failed.title")
                    message:error.localizedDescription?WKLocalizedFormat(@"home.backup.failed.reason",error.localizedDescription):WKLocalized(@"home.backup.failed.message")];
            }
        });
    });
}
// Destructive, so it is confirmed first. Forever regenerates its graphics
// defaults on the next launch; everything else in the UI is backable and kept.
- (void)resetGraphics {
    if (![self foreverActionAllowed]) return;
    NSString *directory=[self foreverWorkingDirectory];
    if (!directory) return;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.reset.confirm.title")
        message:WKLocalized(@"home.reset.confirm.message")
        preferredStyle:UIAlertControllerStyleAlert];
    __weak TKWoWViewController *weakSelf=self;
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.reset.action") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action; [weakSelf performGraphicsReset:directory];
    }]];
    [self presentSheet:sheet anchor:_resetButton];
}
- (void)performGraphicsReset:(NSString *)directory {
    if (_busy || _starting || _sessionUsed || _uiOperation) return;
    _uiOperation=YES; [self render];
    __weak TKWoWViewController *weakSelf=self;
    dispatch_async(TKForeverUIQueue(), ^{
        NSError *error=nil;
        // No backup, no reset: the destructive half never runs alone.
        NSString *backup=[TKForeverUI createUIBackupInWorkingDirectory:directory edition:TKForeverUIEdition error:&error];
        BOOL reset=backup?[TKForeverUI resetGraphicsInWorkingDirectory:directory error:&error]:NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            TKWoWViewController *self=weakSelf; if(!self) return;
            self->_uiOperation=NO; [self render];
            if (!backup) {
                WKLog("ui", @"reset: aborted, no backup: %@", error.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.reset.noBackup.title")
                    message:WKLocalizedFormat(@"home.reset.noBackup.message",error.localizedDescription?:@"")];
            } else if (!reset) {
                WKLog("ui", @"reset: backup kept, settings not reset: %@", error.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.reset.incomplete.title")
                    message:WKLocalizedFormat(@"home.reset.incomplete.message",backup,error.localizedDescription?:@"")];
            } else {
                WKLog("ui", @"reset: graphics removed, backup kept");
                [self presentMessage:WKLocalized(@"home.reset.done.title") message:WKLocalizedFormat(@"home.reset.done.message",backup)];
            }
        });
    });
}
// The browser opens at the game's WTF/Backups folder and the user picks the
// snapshot to bring back. A fresh snapshot of the current state is made first,
// so the restore can itself be undone.
- (void)restoreUI {    if (![self foreverActionAllowed]) return;
    NSString *directory=[self foreverWorkingDirectory];
    if (!directory) return;
    NSError *error=nil;
    NSString *wtf=[TKForeverUI wtfDirectoryInWorkingDirectory:directory create:NO error:&error];
    NSString *backups=wtf?[wtf stringByAppendingPathComponent:@"Backups"]:nil;
    NSArray<NSString *> *zips=backups?[[NSFileManager.defaultManager contentsOfDirectoryAtPath:backups error:NULL]
        filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *bindings) {
            (void)bindings;
            return [name.lowercaseString hasSuffix:@".zip"];
        }]]:@[];
    if (!zips.count) {
        [self presentMessage:WKLocalized(@"home.restore.none.title")
            message:WKLocalized(@"home.restore.none.message")];
        return;
    }
    NSURL *folder=[NSURL fileURLWithPath:backups isDirectory:YES];
    _backupsDirectory=folder.path;
    if (self.chooseBackupFile) { self.chooseBackupFile(folder); return; }
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeZIP]];
    picker.directoryURL=folder;
    picker.allowsMultipleSelection=NO;
    picker.delegate=self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)restoreBackupNamed:(NSString *)name {
    if (![self foreverActionAllowed]) return;
    NSString *directory=[self foreverWorkingDirectory];
    if (!directory) return;
    _uiOperation=YES; [self render];
    __weak TKWoWViewController *weakSelf=self;
    dispatch_async(TKForeverUIQueue(), ^{
        NSError *error=nil;
        NSString *fresh=[TKForeverUI createUIBackupInWorkingDirectory:directory edition:TKForeverUIEdition error:&error];
        BOOL restored=NO;
        if (!fresh) {
            error=[NSError errorWithDomain:TKForeverUIErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey:
                WKLocalizedFormat(@"home.restore.safetyFailed",error.localizedDescription?:@"")}];
        } else {
            restored=[TKForeverUI restoreUIBackupNamed:name inWorkingDirectory:directory edition:TKForeverUIEdition error:&error];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            TKWoWViewController *self=weakSelf; if(!self) return;
            self->_uiOperation=NO; [self render];
            if (restored) {
                WKLog("ui", @"restore: completed from the selected snapshot");
                [self presentMessage:WKLocalized(@"home.restore.done.title") message:WKLocalizedFormat(@"home.restore.done.message",name,fresh)];
            } else {
                WKLog("ui", @"restore: not completed: %@", error.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.restore.failed.title")
                    message:error.localizedDescription?WKLocalizedFormat(@"home.restore.failed.reason",error.localizedDescription):WKLocalized(@"home.restore.failed.message")];
            }
        });
    });
}
// Exactly one `SET GamePadEnable "1"` or `"0"` in the active Config.wtf. It
// changes no bindings and touches neither GamePadConfig_*.json nor
// gamecontrollerdb.txt.
- (void)gamepadChanged:(UISwitch *)sender {
    if (![self foreverActionAllowed]) { sender.on=!_gamepadEnabled; return; }
    NSString *directory=[self foreverWorkingDirectory];
    if (!directory) { sender.on=!_gamepadEnabled; return; }
    BOOL want=sender.on;
    _gamepadEnabled=want;
    _gamepadChangePending=YES;
    _uiOperation=YES; [self render];
    __weak TKWoWViewController *weakSelf=self;
    dispatch_async(TKForeverUIQueue(), ^{
        NSError *error=nil;
        BOOL stored=[TKForeverUI setGamepadUI:want inWorkingDirectory:directory error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            TKWoWViewController *self=weakSelf; if(!self) return;
            self->_gamepadChangePending=NO;
            if (!stored) self->_gamepadEnabled=!want;
            self->_uiOperation=NO; [self render];
            if (stored) {
                WKLog("ui", @"gamepad UI: %@", want?@"enabled":@"disabled");
                [self presentMessage:want?WKLocalized(@"home.gamepad.on.title"):WKLocalized(@"home.gamepad.off.title")
                    message:WKLocalized(@"home.gamepad.message")];
            } else {
                WKLog("ui", @"gamepad UI: not changed: %@", error.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.gamepad.unchanged.title")
                    message:error.localizedDescription?WKLocalizedFormat(@"home.gamepad.unchanged.reason",error.localizedDescription):WKLocalized(@"home.gamepad.unchanged.message")];
            }
        });
    });
}
#pragma mark - Battery Saver

// One master switch, and the two choices it owns take effect at the next launch. A cap that
// started the moment it was chosen would change the pacing of the session under the player's
// hands, and the guest has already been given its pacing for this run.
- (void)batterySaverModeChanged:(UISwitch *)sender {
    if (_busy || _starting || _running || _sessionUsed) {
        sender.on=AKBatterySaverStoredEnabled();
        return;
    }
    AKBatterySaverSetEnabled(sender.on);
    WKLog("ui", @"battery saver mode: %@", sender.on?@"on":@"off (full performance)");
    [self render];
}
// The choices are a page of their own, not a menu, and they are reachable whether the mode is on
// or off: they are remembered on their own and are what the switch turns on.
- (void)openBatterySaverOptions {
    if (_busy || _starting || _running || _sessionUsed) return;
    [self presentPage:[AKBatterySaverOptionsViewController new]];
}
// Battery-saving sound is no longer a switch on this page. It is a performance fix, not a
// preference, so -viewDidLoad turns it on for every launch; the row that used to offer it had
// only one sensible position left.
// This is selected before starting Forever. The guest backing scale is fixed
// when its display bridge loads, so changing it never tears down a live game.
#pragma mark - Device profile and render profile

// The two keys this page owns, and the one the runtime reads. The runtime's key is kept as the
// single source of what the guest is scaled by - AppKit reads it at display-bridge load - so the
// page writes it, derived, rather than having the runtime learn about profiles.
static NSString *const TKDeviceProfileDefaultsKey=@"WolkaraForeverDeviceProfile";
static NSString *const TKRenderProfileDefaultsKey=@"WolkaraForeverRenderProfile";
static NSString *const TKBackingScaleDefaultsKey=@"WolkaraForeverBackingScale";

// "1024 × 768": what a quality renders at on a profile, in the same shape the old fixed labels
// used, so nobody has to learn a new unit to read the row.
static NSString *TKRenderSize(TKDeviceProfile *profile, TKRenderQuality quality) {
    CGFloat scale=[profile backingScaleForQuality:quality];
    if (scale<=0 || profile.nativeWidth<=0 || profile.nativeHeight<=0) return @"";
    return [NSString stringWithFormat:@"%.0f × %.0f", profile.nativeWidth*scale, profile.nativeHeight*scale];
}
static NSString *TKRenderQualityName(TKRenderQuality quality) {
    switch (quality) {
        case TKRenderQualityPerformance: return WKLocalized(@"home.render.performance");
        case TKRenderQualityQuality: return WKLocalized(@"home.render.quality");
        case TKRenderQualityBalanced: break;
    }
    return WKLocalized(@"home.render.balanced");
}
static NSString *TKRenderQualityTitle(TKDeviceProfile *profile, TKRenderQuality quality) {
    NSString *size=TKRenderSize(profile,quality);
    return size.length?[NSString stringWithFormat:@"%@ — %@",TKRenderQualityName(quality),size]
                      :TKRenderQualityName(quality);
}

// The profile chosen by hand, or nil for automatic. Kept as a separate key from the render
// quality: they are two decisions, and a quality chosen on one device is clamped, not silently
// rewritten, when an override points at another.
- (nullable NSString *)deviceProfileOverrideIdentifier {
    NSString *stored=[NSUserDefaults.standardUserDefaults stringForKey:TKDeviceProfileDefaultsKey];
    return stored.length?stored:nil;
}
- (TKDeviceProfile *)selectedDeviceProfile {
    TKDeviceProfile *profile=[TKDeviceProfile resolvedProfileWithOverride:[self deviceProfileOverrideIdentifier]];
    return [profile profileWithWidth:self.view.bounds.size.width height:self.view.bounds.size.height];
}
- (TKDeviceProfile *)thisDeviceProfile {
    TKDeviceProfile *profile=[TKDeviceProfile profileForModelIdentifier:TKDeviceProfile.currentModelIdentifier];
    return [profile profileWithWidth:self.view.bounds.size.width height:self.view.bounds.size.height];
}
- (BOOL)deviceProfileIsThisDevice {
    return [[self selectedDeviceProfile].identifier isEqual:[self thisDeviceProfile].identifier];
}
- (NSString *)deviceProfileName {
    TKDeviceProfile *profile=[self selectedDeviceProfile];
    return profile.displayName.length?profile.displayName:WKLocalized(@"home.profile.unknown");
}
// The quality the runtime will render at. Read through the migration: a build before this table
// stored a bare backing scale, and that is what everybody already has set.
- (TKRenderQuality)effectiveRenderQuality {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    TKDeviceProfile *device=[self selectedDeviceProfile];
    NSNumber *stored=[TKDeviceProfile qualityForName:[defaults stringForKey:TKRenderProfileDefaultsKey]];
    TKRenderQuality wanted=0;
    if (stored) wanted=stored.integerValue;
    else if ([defaults objectForKey:TKBackingScaleDefaultsKey])
        wanted=[TKDeviceProfile qualityForBackingScale:[defaults doubleForKey:TKBackingScaleDefaultsKey]];
    else wanted=device.recommendedQuality;
    // A stored Quality on hardware that does not offer it - an override, or a device that has
    // since changed - is clamped rather than used or quietly rewritten.
    if (wanted>device.highestQuality) wanted=device.highestQuality;
    if ([device backingScaleForQuality:wanted]<=0) wanted=device.recommendedQuality;
    return wanted;
}
// Earlier builds treated every iPhone as unknown and only offered Performance.
// Migrate that automatic profile once, keeping manual device overrides intact.
- (void)migratePhoneRenderProfile {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    if ([self thisDeviceProfile].family!=TKDeviceFamilyPhone || [defaults boolForKey:@"WolkaraForeverPhoneDisplayV1"]) return;
    if (![self deviceProfileOverrideIdentifier])
        [self writeDeviceProfileOverride:nil quality:TKRenderQualityBalanced];
    [defaults setBool:YES forKey:@"WolkaraForeverPhoneDisplayV1"];
}
- (void)prepareRenderProfileForStartup {
    // Resolve before any guest adapter caches the scale. The UI's recommendation
    // and the running renderer must agree even when no setting was ever stored.
    [self writeDeviceProfileOverride:[self deviceProfileOverrideIdentifier] quality:[self effectiveRenderQuality]];
    TKDeviceProfile *device=[self selectedDeviceProfile];
    WKLog("ui", @"guest display: window=%.0fx%.0f target=%@",self.view.bounds.size.width,
          self.view.bounds.size.height,TKRenderSize(device,[self effectiveRenderQuality]));
}
- (NSString *)renderProfileDescription {
    return TKRenderQualityTitle([self selectedDeviceProfile],[self effectiveRenderQuality]);
}
// Everything this page owns, in one write, so the three cannot disagree: the override, the
// quality behind it, and the scale the runtime actually reads.
- (void)writeDeviceProfileOverride:(nullable NSString *)identifier quality:(TKRenderQuality)quality {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    if (identifier.length) [defaults setObject:identifier forKey:TKDeviceProfileDefaultsKey];
    else [defaults removeObjectForKey:TKDeviceProfileDefaultsKey];
    TKDeviceProfile *device=[self selectedDeviceProfile];
    if (quality>device.highestQuality || [device backingScaleForQuality:quality]<=0)
        quality=device.recommendedQuality;
    [defaults setObject:[TKDeviceProfile nameForQuality:quality] forKey:TKRenderProfileDefaultsKey];
    CGFloat scale=[device backingScaleForQuality:quality];
    [defaults setObject:@(scale) forKey:TKBackingScaleDefaultsKey];
    // Redacted diagnostics: which profile, which hardware, which scale. The device's own
    // identifier is the model, never the user's UDID, account or signing team.
    WKLog("ui", @"render profile: profile=%@ model=%@ quality=%@ scale=%.2f",
          device.identifier, [TKDeviceProfile currentModelIdentifier]?:@"unknown",
          [TKDeviceProfile nameForQuality:quality], scale);
}
// Which device this is, and which profile it is rendering with. An override is named as one on
// every surface it appears on, because it is a comparison and not a claim about this iPad.
- (void)chooseDeviceProfile {
    if (_busy || _starting || _running || _sessionUsed) { WKLog("ui", @"device profile: declined while the page is busy"); return; }
    TKDeviceProfile *actual=[self thisDeviceProfile];
    NSString *actualName=actual.displayName.length?actual.displayName:WKLocalized(@"home.profile.unknown");
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.profile.title")
        message:WKLocalizedFormat(@"home.profile.message",actualName)
        preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *override=[self deviceProfileOverrideIdentifier];
    // Automatic first: it is the recommendation and the way back from an override.
    NSString *automaticTitle=WKLocalizedFormat(@"home.profile.automatic",actualName);
    [sheet addAction:[UIAlertAction actionWithTitle:override?automaticTitle
        :[@"✓ " stringByAppendingString:automaticTitle] style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
        [self writeDeviceProfileOverride:nil quality:[self effectiveRenderQuality]];
        WKLog("ui", @"device profile: automatic (%@)", actual.identifier);
        [self render];
    }]];
    for (TKDeviceProfile *profile in TKDeviceProfile.profiles) {
        // The device we are on is the Automatic action above, not a choice of its own.
        if ([profile.identifier isEqual:actual.identifier]) continue;
        BOOL chosen=[profile.identifier isEqual:override];
        NSString *size=TKDeviceProfileSizeDescription(profile);
        NSString *title=size.length?[NSString stringWithFormat:@"%@ — %@",profile.displayName,size]:profile.displayName;
        if (chosen) title=[@"✓ " stringByAppendingString:title];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            [self writeDeviceProfileOverride:profile.identifier quality:[self effectiveRenderQuality]];
            // The profile decides which render scales are offered, so a report that says "the
            // page was slow" cannot be read without knowing which one was in force.
            WKLog("ui", @"device profile: preview %@ (%@) over %@", profile.identifier,
                  TKDeviceProfileSizeDescription(profile), actual.identifier);
            [self render];
            [self presentMessage:WKLocalized(@"home.profile.override.title")
                message:WKLocalizedFormat(@"home.profile.override.message",profile.displayName,actualName)];
        }]];
    }
    [self presentSheet:sheet anchor:_deviceProfileButton];
}
// The render profile is Forever's own scale and nothing else. It used to write the game's
// Config.wtf and take a UI backup on the way; the plan this page follows says a performance
// choice never edits the game's files, so that part is gone. Reset to Default Graphical
// Settings is the row that touches those, and it says so.
- (void)chooseRenderProfile {
    if (_busy || _starting || _running || _sessionUsed) return;
    TKDeviceProfile *device=[self selectedDeviceProfile];
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.render.title")
        message:WKLocalizedFormat(@"home.render.message",[self deviceProfileName])
        preferredStyle:UIAlertControllerStyleActionSheet];
    TKRenderQuality current=[self effectiveRenderQuality];
    for (NSNumber *each in @[@(TKRenderQualityPerformance),@(TKRenderQualityBalanced),@(TKRenderQualityQuality)]) {
        TKRenderQuality quality=each.integerValue;
        // Never offer a quality this hardware has not been measured at. Hiding it is the honest
        // answer: a level that is offered and then cannot hold its frame budget is worse than
        // one that is not there.
        if (quality>device.highestQuality || [device backingScaleForQuality:quality]<=0) continue;
        NSString *title=TKRenderQualityTitle(device,quality);
        if (quality==current) title=[@"✓ " stringByAppendingString:title];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            [self applyRenderQuality:quality];
        }]];
    }
    [self presentSheet:sheet anchor:_renderProfileButton];
}
- (void)applyRenderQuality:(TKRenderQuality)quality {
    TKDeviceProfile *device=[self selectedDeviceProfile];
    // Raising the load above the recommendation asks first. The recommendation is what this
    // hardware was measured at; going past it is a choice a person makes knowingly.
    if (quality>device.recommendedQuality) {
        [self confirmRenderQuality:quality];
        return;
    }
    [self writeDeviceProfileOverride:[self deviceProfileOverrideIdentifier] quality:quality];
    [self render];
    [self presentMessage:WKLocalized(@"home.render.ready.title")
        message:WKLocalizedFormat(@"home.render.ready.message",TKRenderQualityTitle(device,quality))];
}
// What a choice above the recommendation costs, in words true on every device, then what was
// measured at Quality on this profile's own hardware, when it measured anything.
- (NSString *)renderConfirmationMessageForQuality:(TKRenderQuality)quality {
    TKDeviceProfile *device=[self selectedDeviceProfile];
    NSString *size=TKRenderSize(device,quality), *name=[self deviceProfileName];
    if (quality!=TKRenderQualityQuality)
        return WKLocalizedFormat(@"home.render.confirm.balanced",size,name);
    NSString *message=WKLocalizedFormat(@"home.render.confirm.quality",size,name);
    NSString *finding=nil;
    switch (device.qualityFinding) {
        case TKQualityFindingMissedFrameBudget: finding=WKLocalized(@"home.render.confirm.finding.missedBudget"); break;
        case TKQualityFindingGraphicsWork: finding=WKLocalized(@"home.render.confirm.finding.graphicsWork"); break;
        case TKQualityFindingNone: break;
    }
    return finding.length?[NSString stringWithFormat:@"%@ %@",message,finding]:message;
}
- (void)confirmRenderQuality:(TKRenderQuality)quality {
    TKDeviceProfile *device=[self selectedDeviceProfile];
    NSString *title=TKRenderQualityTitle(device,quality);
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.render.confirm.title")
        message:[self renderConfirmationMessageForQuality:quality]
        preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalizedFormat(@"home.render.confirm.yes",TKRenderQualityName(quality))
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [self writeDeviceProfileOverride:[self deviceProfileOverrideIdentifier] quality:quality];
        [self render];
        [self presentMessage:WKLocalized(@"home.render.ready.title")
            message:WKLocalizedFormat(@"home.render.ready.message",title)];
    }]];
    [self presentSheet:sheet anchor:_renderProfileButton];
}
// Navigation only: the Files browser opens at Forever's WTF folder. The folder is
// created only here, only for a ready Forever installation, and nothing else is.
- (void)openSettingsFolder {
    if (![self foreverActionAllowed]) return;
    NSString *directory=[self foreverWorkingDirectory];
    if (!directory) return;
    NSError *error=nil;
    NSString *wtf=[TKForeverUI wtfDirectoryInWorkingDirectory:directory create:YES error:&error];
    if (!wtf) { [self presentMessage:WKLocalized(@"home.settingsFolder.unavailable.title")
        message:error.localizedDescription?WKLocalizedFormat(@"home.settingsFolder.unavailable.reason",error.localizedDescription):WKLocalized(@"home.settingsFolder.unavailable.message")]; return; }
    NSURL *folder=[NSURL fileURLWithPath:wtf isDirectory:YES];
    if (self.openSettingsFolderURL) { self.openSettingsFolderURL(folder); return; }
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeFolder]];
    picker.directoryURL=folder;
    picker.allowsMultipleSelection=NO;
    picker.delegate=self;
    [self presentViewController:picker animated:YES completion:nil];
}
static NSString *InterfaceModeLabel(NSString *name) {    if ([name isEqual:AKInterfaceModeIPadOS]) return WKLocalized(@"home.launcher.interfaceMode.ipados");
    if ([name isEqual:AKInterfaceModeIOSDuo]) return WKLocalized(@"home.launcher.interfaceMode.iosduo");
    if ([name isEqual:AKInterfaceModeIPadTouch]) return WKLocalized(@"home.launcher.interfaceMode.ipadtouch");
    return WKLocalized(@"home.launcher.interfaceMode.ios");
}
// Which interface this launcher drives: Automatic, iPadOS, iOS, iOS on Duo or iPad touch. Automatic is the
// device's own answer and is labelled with what it resolves to. An explicit choice always wins.
- (void)chooseInterfaceMode {
    if (_busy || _starting || _running || _sessionUsed) {
        WKLog("ui", @"interface mode: declined while the page is busy");
        return;
    }
    NSString *current=AKInterfaceModeStoredName();
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.launcher.interfaceMode.title")
        message:WKLocalized(@"home.launcher.interfaceMode.message")
        preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *automatic=WKLocalizedFormat(@"home.launcher.interfaceMode.auto.value",
        InterfaceModeLabel(AKInterfaceModeAutomaticName()));
    NSArray<NSArray<NSString *> *> *choices=@[@[AKInterfaceModeAuto, automatic],
                                              @[AKInterfaceModeIPadOS, InterfaceModeLabel(AKInterfaceModeIPadOS)],
                                              @[AKInterfaceModeIOS, InterfaceModeLabel(AKInterfaceModeIOS)],
                                              @[AKInterfaceModeIOSDuo, InterfaceModeLabel(AKInterfaceModeIOSDuo)],
                                              @[AKInterfaceModeIPadTouch, InterfaceModeLabel(AKInterfaceModeIPadTouch)]];
    for (NSArray<NSString *> *choice in choices) {
        NSString *title=choice[1];
        if ([current isEqualToString:choice[0]]) title=[@"✓ " stringByAppendingString:title];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            [self applyInterfaceModeNamed:choice[0]];
        }]];
    }
    [self presentSheet:sheet anchor:_interfaceModeButton];
}
// One key, and nothing else. A mode is a setting the guest reads on its next use; it is not
// an installation, a disable, a removal or an update, and this path touches no package.
- (void)applyInterfaceModeNamed:(NSString *)name {
    [NSUserDefaults.standardUserDefaults setObject:name forKey:AKInterfaceModeDefaultsKey];
    if ([name isEqual:AKInterfaceModeIPadTouch]) [NSUserDefaults.standardUserDefaults removeObjectForKey:AKTouchCrashGuardDefaultsKey];
    WKLog("ui", @"interface mode: %@ (resolves to %@)", name, AKInterfaceModeName());
    [self render];
}
// How a gamepad element reads in a list. Short, because these are the labels on the controls.
static NSString *ElementLabel(NSString *element) {
    static NSDictionary *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = @{GCInputButtonA:@"A", GCInputButtonB:@"B", GCInputButtonX:@"X", GCInputButtonY:@"Y",
                   GCInputLeftShoulder:@"LB", GCInputLeftTrigger:@"LT", GCInputRightTrigger:@"RT",
                   GCInputRightShoulder:@"RB", GCInputButtonMenu:@"Menu",
                   GCInputLeftThumbstick:@"Left stick", GCInputRightThumbstick:@"Right stick",
                   @"dpad.up":@"D-pad ↑", @"dpad.right":@"D-pad →", @"dpad.down":@"D-pad ↓",
                   @"dpad.left":@"D-pad ←"};
    });
    return labels[element] ?: element;
}
// The arrangement rows. They write only the dictionary the on-screen controls read, through
// the same functions the adapter uses, so a choice here is what the next guest starts with; it
// touches no game file and no package.
//
// Four rows, four decisions. This used to be one sheet that held a starting point, every saved
// arrangement, the save prompt, twelve control mappings, the reserved area and the delete list
// at once; the rows below say which of those a person is doing before they are shown any of it.

// Create: a starting point becomes the layout, then it is named. The name is how it is found
// again under Restore.
- (void)createInterfaceSetup {
    if (_busy || _starting || _running || _sessionUsed) {
        WKLog("ui", @"interface setup: declined while the page is busy");
        return;
    }
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.launcher.layout.createTitle")
        message:WKLocalized(@"home.launcher.layout.createMessage")
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak TKWoWViewController *weakSelf=self;
    for (NSString *template in AKLayoutTemplateNames()) {
        NSString *title=WKLocalized([@"home.launcher.interfaceSetup.template." stringByAppendingString:template]);
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            TKWoWViewController *self=weakSelf; if(!self) return;
            AKLayoutApplyTemplate(defaults, template);
            WKLog("ui", @"interface setup: created from %@", template);
            [self render];
            [self saveInterfaceSetup];
        }]];
    }
    [self presentSheet:sheet anchor:_layoutCreateButton];
}

// Restore: an arrangement this app saved, or one from a backup file.
- (void)restoreInterfaceSetup {
    if (_busy || _starting || _running || _sessionUsed) {
        WKLog("ui", @"interface setup: declined while the page is busy");
        return;
    }
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.launcher.layout.restoreTitle")
        message:WKLocalized(@"home.launcher.layout.restoreMessage")
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak TKWoWViewController *weakSelf=self;
    for (NSString *name in AKLayoutSavedNames(defaults)) {
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            TKWoWViewController *self=weakSelf; if(!self) return;
            if (AKLayoutApplyProfile(defaults, name)) WKLog("ui", @"interface setup: restored %@", name);
            [self render];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.launcher.layout.restoreFile")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf importInterfaceSetup];
    }]];
    if (AKLayoutSavedNames(defaults).count) {
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.launcher.interfaceSetup.delete")
            style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            [weakSelf deleteInterfaceSetup];
        }]];
    }
    [self presentSheet:sheet anchor:_layoutRestoreButton];
}

// Backup: the layout, out of the app as one JSON file, through the system's own share sheet so
// it can go to Files, to Mail, or anywhere else. Nothing is written inside the app.
- (void)backupInterfaceSetup {
    if (_busy || _starting || _running || _sessionUsed) return;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *payload=[NSMutableDictionary new];
    payload[@"format"]=@"WolkaraForever.ControllerLayout";
    payload[@"version"]=@(AKLayoutSchemaVersion);
    id layout=[defaults objectForKey:AKLayoutStoredKey];
    if ([layout isKindOfClass:NSDictionary.class]) payload[@"layout"]=layout;
    id profiles=[defaults objectForKey:AKLayoutProfilesKey];
    if ([profiles isKindOfClass:NSDictionary.class]) payload[@"profiles"]=profiles;
    NSISO8601DateFormatter *clock=[NSISO8601DateFormatter new];
    payload[@"exported"]=[clock stringFromDate:NSDate.date];
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:payload
        options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:&error];
    if (!data) {
        WKLog("ui", @"interface setup: the layout could not be written: %@", error.localizedDescription?:@"unknown reason");
        [self presentMessage:WKLocalized(@"home.launcher.layout.backupFailed.title")
                     message:error.localizedDescription?:WKLocalized(@"home.launcher.layout.backupFailed.message")];
        return;
    }
    NSString *name=[NSString stringWithFormat:@"WolkaraForever-Layout-%@.json",
        [clock stringFromDate:NSDate.date]];
    name=[name stringByReplacingOccurrencesOfString:@":" withString:@"-"];
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:name];
    if (![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
        WKLog("ui", @"interface setup: the layout could not be saved: %@", error.localizedDescription?:@"unknown reason");
        [self presentMessage:WKLocalized(@"home.launcher.layout.backupFailed.title")
                     message:error.localizedDescription?:WKLocalized(@"home.launcher.layout.backupFailed.message")];
        return;
    }
    WKLog("ui", @"interface setup: backed up");
    UIActivityViewController *share=[[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    share.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    share.popoverPresentationController.sourceView=_layoutBackupButton;
    share.popoverPresentationController.sourceRect=_layoutBackupButton.bounds;
    [self presentViewController:share animated:YES completion:nil];
}

// Restore from a file: the JSON Backup wrote. It is read here and applied through the same
// merge the templates use, so a later build's keys in the live dictionary survive.
- (void)importInterfaceSetup {
    _layoutImportPending=YES;
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeJSON]];
    picker.allowsMultipleSelection=NO;
    picker.delegate=self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)applyInterfaceSetupFromURL:(NSURL *)url {
    NSError *error=nil;
    NSData *data=[NSData dataWithContentsOfURL:url options:0 error:&error];
    NSDictionary *payload=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:&error]:nil;
    NSDictionary *layout=[payload[@"layout"] isKindOfClass:NSDictionary.class]?payload[@"layout"]:nil;
    if (![payload isKindOfClass:NSDictionary.class] ||
        ![payload[@"format"] isEqual:@"WolkaraForever.ControllerLayout"] || !layout) {
        WKLog("ui", @"interface setup: that file is not a layout backup");
        [self presentMessage:WKLocalized(@"home.launcher.layout.importFailed.title")
                     message:WKLocalized(@"home.launcher.layout.importFailed.message")];
        return;
    }
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    AKLayoutApplyPayload(defaults, layout);
    // The saved arrangements in the file are kept as well, so a backup restores what its own
    // Restore list showed on the day it was written.
    NSDictionary *profiles=[payload[@"profiles"] isKindOfClass:NSDictionary.class]?payload[@"profiles"]:nil;
    if (profiles.count) [defaults setObject:profiles forKey:AKLayoutProfilesKey];
    WKLog("ui", @"interface setup: restored from a backup file");
    [self render];
    [self presentMessage:WKLocalized(@"home.launcher.layout.importDone.title")
                 message:WKLocalized(@"home.launcher.layout.importDone.message")];
}

// Edit: the layout in force - what each control sends, the area the controls leave alone, the
// arrangement and its stick buttons.
- (void)chooseInterfaceSetup {
    if (_busy || _starting || _running || _sessionUsed) {
        WKLog("ui", @"interface setup: declined while the page is busy");
        return;
    }
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.launcher.interfaceSetup.title")
        message:WKLocalized(@"home.launcher.interfaceSetup.message")
        preferredStyle:UIAlertControllerStyleActionSheet];
    // The controls themselves, each named with the element it sends, so changing one is a
    // single step from here rather than a menu inside a menu.
    for (NSString *slot in AKLayoutSlots()) {
        NSString *title=[NSString stringWithFormat:@"%@ → %@", ElementLabel(slot),
                         ElementLabel(AKLayoutElementForSlot(defaults, slot))];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) { [self chooseElementForSlot:slot]; }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.launcher.interfaceSetup.reserve")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) { [self reserveInterfaceArea]; }]];
    // Touch Controller 2. The arrangement, the stick buttons and the ability zones live in the
    // same dictionary the controls read, so a choice here is what the next guest draws - and
    // Simple can be turned off again without losing anything the player placed in either
    // arrangement. These are additions to this sheet; no row of it moved.
    NSString *mode = AKLayoutMode(defaults);
    BOOL simple = [mode isEqualToString:AKLayoutModeSimple];
    NSString *simpleTitle = simple ? [@"✓ " stringByAppendingString:WKLocalized(@"home.launcher.interfaceSetup.simple")]
                                  : WKLocalized(@"home.launcher.interfaceSetup.simple");
    [sheet addAction:[UIAlertAction actionWithTitle:simpleTitle style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
        if (AKLayoutSetMode(defaults, simple ? AKLayoutModeFull : AKLayoutModeSimple))
            WKLog("ui", @"interface setup: %@ layout", simple ? @"full" : @"simple");
        [self render];
    }]];
    BOOL stickButtons = AKLayoutStickButtons(defaults);
    NSString *stickTitle = stickButtons ? [@"✓ " stringByAppendingString:WKLocalized(@"home.launcher.interfaceSetup.stickButtons")]
                                       : WKLocalized(@"home.launcher.interfaceSetup.stickButtons");
    [sheet addAction:[UIAlertAction actionWithTitle:stickTitle style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
        AKLayoutSetStickButtons(defaults, !stickButtons);
        WKLog("ui", @"interface setup: stick buttons %@", stickButtons ? @"off" : @"on");
        [self render];
    }]];
    NSArray<NSDictionary<NSString *, id> *> *zones = AKLayoutAbilityZones(defaults);
    [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.launcher.interfaceSetup.addZone")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        // An element nothing else is on, so a new zone does something the moment it is placed.
        NSString *element = nil;
        for (NSString *candidate in AKLayoutZoneElements()) {
            BOOL used = NO;
            for (NSDictionary *zone in AKLayoutAbilityZones(defaults))
                if ([zone[@"element"] isEqual:candidate]) used = YES;
            if (!used) { element = candidate; break; }
        }
        NSUInteger count = AKLayoutAbilityZones(defaults).count;
        if (!element || !AKLayoutAddAbilityZone(defaults, element, 0.44 + 0.06 * count, 0.47))
            WKLog("ui", @"interface setup: no ability zone added");
        [self render];
    }]];
    if (zones.count) {
        [sheet addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.launcher.interfaceSetup.clearZones")
            style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            AKLayoutClearAbilityZones(defaults);
            WKLog("ui", @"interface setup: ability zones cleared");
            [self render];
        }]];
    }
    [self presentSheet:sheet anchor:_interfaceSetupButton];
}
- (void)chooseElementForSlot:(NSString *)slot {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSString *current=AKLayoutElementForSlot(defaults, slot);
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:ElementLabel(slot)
        message:WKLocalized(@"home.launcher.interfaceSetup.buttons.choose")
        preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *element in AKLayoutElements()) {
        NSString *title=ElementLabel(element);
        if ([element isEqualToString:current]) title=[@"✓ " stringByAppendingString:title];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            if (!AKLayoutSetElement(defaults, element, slot))
                WKLog("ui", @"interface setup: %@ cannot send %@ (another control already does)", slot, element);
            [self render];
        }]];
    }
    [self presentSheet:sheet anchor:_interfaceSetupButton];
}
- (void)reserveInterfaceArea {
    TKAreaPickerViewController *picker=[TKAreaPickerViewController new];
    picker.modalPresentationStyle=UIModalPresentationOverFullScreen;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    __weak TKWoWViewController *weakSelf=self;
    picker.onArea=^(CGRect area) {
        if (!AKLayoutAddKeepFreeArea(defaults, area.origin.x, area.origin.y,
                                     area.size.width, area.size.height))
            WKLog("ui", @"interface setup: never mind - that area was refused");
        [weakSelf render];
    };
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)saveInterfaceSetup {
    UIAlertController *prompt=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.launcher.interfaceSetup.saveTitle")
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder=WKLocalized(@"home.launcher.interfaceSetup.savePlaceholder");
    }];
    [prompt addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.cancel") style:UIAlertActionStyleCancel handler:nil]];
    [prompt addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.ok") style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
        NSString *name=[prompt.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (AKLayoutSaveProfile(NSUserDefaults.standardUserDefaults, name))
            WKLog("ui", @"interface setup: saved %@", name);
        [self render];
    }]];
    [self presentViewController:prompt animated:YES completion:nil];
}
- (void)deleteInterfaceSetup {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.launcher.interfaceSetup.delete")
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak TKWoWViewController *weakSelf=self;
    for (NSString *name in AKLayoutSavedNames(defaults)) {
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDestructive
            handler:^(__unused UIAlertAction *action) {
            TKWoWViewController *self=weakSelf; if(!self) return;
            AKLayoutDeleteProfile(defaults, name);
            WKLog("ui", @"interface setup: deleted %@", name);
            [self render];
        }]];
    }
    [self presentSheet:sheet anchor:_layoutRestoreButton];
}
// The recommendation row. It opens the Add-On Manager, which is where a package is chosen
// and installed explicitly; pressing the row never installs anything by itself. It offers
// this product's own add-on, whose packaged release ships in the app, in either interface.
- (void)openRecommendedAddons {
    NSError *error=nil;
    NSString *addons=[self addOnsDirectoryWithError:&error];
    if (!addons) { [self presentAddonsUnavailable:error]; return; }
    TKAddonRecommendation recommendation=TKAddonRecommendationWolkaraRoue;
    WKLog("ui", @"recommendation: opening the add-on manager for WolkaraRoue");
    TKWoWAddonManagerViewController *manager=[[TKWoWAddonManagerViewController alloc]
        initWithAddOnsDirectory:addons edition:_product[@"name"] recommendation:recommendation];
    [self presentPage:manager];
}
- (void)presentAddonsUnavailable:(nullable NSError *)error {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.addons.unavailable.title")
        message:error.localizedDescription?WKLocalizedFormat(@"home.addons.unavailable.reason",error.localizedDescription):WKLocalized(@"home.addons.unavailable.message")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.ok") style:UIAlertActionStyleDefault handler:nil]];
    WKPresentWhenFree(self, ^{ [self presentViewController:alert animated:YES completion:nil]; });
}
- (nullable NSString *)addOnsDirectoryWithError:(NSError **)error {
    NSString *directory=[_library workingDirectoryForApp:_installation.app error:error];
    return directory?[directory stringByAppendingPathComponent:@"Interface/AddOns"]:nil;
}

- (void)previewAddonBrowser {
    [self loadViewIfNeeded];
    NSError *error=nil;
    // The preview can arrive before the first check has finished; resolve the
    // library's app directly rather than depending on _installation.
    TKApp *app=_installation.app;
    if (!app) { [_library discover]; app=_library.defaultApp; }
    NSString *directory=app?[_library workingDirectoryForApp:app error:&error]:nil;
    NSString *addons=directory?[directory stringByAppendingPathComponent:@"Interface/AddOns"]:nil;
    if (!addons) { WKLog("ui", @"addons preview: %@", error.localizedDescription ?: @"no installation"); return; }
    NSString *edition=_product[@"name"]?:@"Forever";
    TKWoWAddonManagerViewController *manager=[[TKWoWAddonManagerViewController alloc]
        initWithAddOnsDirectory:addons edition:edition browse:YES];
    [self presentPage:manager];
}
- (void)manageAddons {
    NSError *error=nil;
    NSString *addons=[self addOnsDirectoryWithError:&error];
    if (!addons) { [self presentAddonsUnavailable:error]; return; }
    TKWoWAddonManagerViewController *manager=[[TKWoWAddonManagerViewController alloc] initWithAddOnsDirectory:addons edition:_product[@"name"]];
    [self presentPage:manager];
}

#pragma mark - Add-on folder backups

// The add-on rows' one rule, written once: the game must be there, nothing may be starting or
// running, and no other file operation may be in flight.
- (BOOL)addonFileActionAllowed {
    return _installation.app && !_busy && !_starting && !_running && !_sessionUsed && !_uiOperation &&
        !TKAddonInstallQueue.shared.activeCount;
}

- (NSProgress *)beginAddonProgressOn:(UIButton *)button {
    _uiOperation=YES; _addonProgressButton=button;
    _addonProgress=[NSProgress discreteProgressWithTotalUnitCount:1];
    __weak TKWoWViewController *weakSelf=self;
    _addonProgressTimer=[NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        if (weakSelf) [weakSelf showAddonProgress]; else [timer invalidate];
    }];
    [NSRunLoop.mainRunLoop addTimer:_addonProgressTimer forMode:NSRunLoopCommonModes];
    [self render];
    return _addonProgress;
}
- (void)endAddonProgress {
    [_addonProgressTimer invalidate]; _addonProgressTimer=nil;
    _addonProgress=nil; _addonProgressButton=nil; _uiOperation=NO;
    [self render];
}
// The add-on rows say how far their own work is: a line that fills along the bottom, and a
// percentage at the end.
- (void)showAddonProgress {
    TKAddonInstallQueue *queue=TKAddonInstallQueue.shared;
    NSString *(^percent)(double)=^(double fraction) {
        return [NSNumberFormatter localizedStringFromNumber:@(fraction) numberStyle:NSNumberFormatterPercentStyle];
    };
    NSUInteger jobs=queue.activeCount;
    [self showProgress:jobs?queue.fraction:-1
        text:jobs?percent(queue.fraction):nil title:jobs?WKLocalizedFormat(@"home.addons.inProgress",(unsigned long)jobs):nil on:_addonsButton];
    for (UIButton *button in @[_addonsBackupButton,_addonsRestoreButton]) {
        BOOL working=button==_addonProgressButton;
        double done=working?_addonProgress.fractionCompleted:-1;
        [self showProgress:done text:working?percent(done):nil
            title:working?WKLocalized(button==_addonsBackupButton?@"home.addons.backup.working":@"home.addons.restore.working"):nil on:button];
    }
}
- (void)showProgress:(double)fraction text:(NSString *)text title:(NSString *)title on:(UIButton *)button {
    static const NSInteger LineTag=7101, TextTag=7102;
    UIProgressView *line=[button viewWithTag:LineTag];
    UILabel *label=[button viewWithTag:TextTag];
    if (fraction<0) { [line removeFromSuperview]; [label removeFromSuperview]; button.accessibilityValue=nil; return; }
    if (!line) {
        line=[[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault]; line.tag=LineTag;
        line.progressTintColor=Gold(); line.trackTintColor=UIColor.clearColor; line.isAccessibilityElement=NO;
        label=Label(13,UIFontWeightRegular,Muted()); label.tag=TextTag; label.isAccessibilityElement=NO;
        for (UIView *view in @[line,label]) { view.translatesAutoresizingMaskIntoConstraints=NO; view.userInteractionEnabled=NO; [button addSubview:view]; }
        [NSLayoutConstraint activateConstraints:@[
            [line.leadingAnchor constraintEqualToAnchor:button.leadingAnchor constant:12],
            [line.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-12],
            [line.bottomAnchor constraintEqualToAnchor:button.bottomAnchor],
            [label.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-12],
            [label.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
        ]];
    }
    line.progress=(float)fraction; label.text=text; button.accessibilityValue=text;
    if (title && ![button.configuration.title isEqual:title]) {
        UIButtonConfiguration *configuration=button.configuration;
        configuration.title=title; configuration.baseForegroundColor=Gold();
        button.configuration=configuration;
    }
}
- (void)addonJobsChanged {
    BOOL active=TKAddonInstallQueue.shared.activeCount>0;
    // The rows that wait for the add-ons change only when the last one ends or the first begins.
    if (active==_addonsBackupButton.enabled || !active) [self render]; else [self showAddonProgress];
    if (active || !_launchAfterAddons) return;
    TKApp *app=_launchAfterAddons; _launchAfterAddons=nil;
    if (!self.presentedViewController && self.view.window && self.navigationController.topViewController==self) [self launchReadyApp:app];
}
// The game reads its add-on folder as it starts, so it does not start while that is changing.
- (void)askAboutAddonsBeforeStarting:(TKApp *)app {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.addons.busy.title")
        message:WKLocalized(@"home.addons.busy.message") preferredStyle:UIAlertControllerStyleAlert];
    __weak TKWoWViewController *weakSelf=self;
    void (^playAfter)(BOOL)=^(BOOL stop) {
        TKWoWViewController *self=weakSelf; if(!self) return;
        self->_launchAfterAddons=app;
        if (stop) [TKAddonInstallQueue.shared stopAll];
        [self addonJobsChanged];
    };
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.addons.busy.wait") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) { playAfter(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.addons.busy.stop") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) { playAfter(YES); }]];
    [alert addAction:[UIAlertAction actionWithTitle:WKLocalized(@"common.cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *a) {
        TKWoWViewController *self=weakSelf; if (self) self->_launchAfterAddons=nil;
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

// The whole add-on folder as one ZIP. This is the only thing in the app that archives add-ons,
// and it runs when this row is pressed: there is no list to keep in step and no sweep that can
// leave a row saying "Updating…".
- (void)backupAddons {
    if (![self addonFileActionAllowed]) return;
    NSError *error=nil;
    NSString *addons=[self addOnsDirectoryWithError:&error];
    if (!addons) { [self presentAddonsUnavailable:error]; return; }
    WKLog("ui", @"addons backup: starting");
    NSProgress *progress=[self beginAddonProgressOn:_addonsBackupButton];
    __weak TKWoWViewController *weakSelf=self;
    dispatch_async(TKForeverUIQueue(), ^{
        NSError *failure=nil;
        [progress becomeCurrentWithPendingUnitCount:1];
        NSString *name=TKAddonBackupCreate(addons,&failure);
        [progress resignCurrent];
        dispatch_async(dispatch_get_main_queue(), ^{
            TKWoWViewController *self=weakSelf; if(!self) return;
            [self endAddonProgress];
            if (name) {
                WKLog("ui", @"addons backup: wrote a snapshot");
                [self presentMessage:WKLocalized(@"home.addons.backup.done.title")
                    message:WKLocalizedFormat(@"home.addons.backup.done.message",name)];
            } else {
                WKLog("ui", @"addons backup: failed: %@", failure.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.addons.backup.failed.title")
                    message:failure.localizedDescription?:WKLocalized(@"home.addons.backup.failed.message")];
            }
        });
    });
}

// Replacing the folder is destructive, so it is confirmed first, and the confirmation names the
// backup that will be put back.
- (void)restoreAddons {
    if (![self addonFileActionAllowed]) return;
    NSError *error=nil;
    NSString *addons=[self addOnsDirectoryWithError:&error];
    if (!addons) { [self presentAddonsUnavailable:error]; return; }
    NSError *failure=nil;
    NSArray<NSString *> *names=TKAddonBackupNames(addons,&failure);
    if (!names.count) {
        [self presentMessage:WKLocalized(@"home.addons.restore.none.title")
            message:failure.localizedDescription?:WKLocalized(@"home.addons.restore.none.message")];
        return;
    }
    UIAlertController *sheet=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.addons.restore.title")
        message:WKLocalized(@"home.addons.restore.message")
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak TKWoWViewController *weakSelf=self;
    for (NSString *name in names) {
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            TKWoWViewController *self=weakSelf; if(!self) return;
            [self confirmAddonRestoreNamed:name addons:addons];
        }]];
    }
    [self presentSheet:sheet anchor:_addonsRestoreButton];
}
- (void)confirmAddonRestoreNamed:(NSString *)name addons:(NSString *)addons {
    UIAlertController *confirm=[UIAlertController alertControllerWithTitle:WKLocalized(@"home.addons.restore.confirm.title")
        message:WKLocalizedFormat(@"home.addons.restore.confirm.message",name)
        preferredStyle:UIAlertControllerStyleAlert];
    __weak TKWoWViewController *weakSelf=self;
    [confirm addAction:[UIAlertAction actionWithTitle:WKLocalized(@"home.addons.restore.action")
        style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        TKWoWViewController *self=weakSelf; if(!self) return;
        [self performAddonRestoreNamed:name addons:addons];
    }]];
    [self presentSheet:confirm anchor:_addonsRestoreButton];
}
- (void)performAddonRestoreNamed:(NSString *)name addons:(NSString *)addons {
    if (![self addonFileActionAllowed]) return;
    WKLog("ui", @"addons restore: starting");
    NSProgress *progress=[self beginAddonProgressOn:_addonsRestoreButton];
    __weak TKWoWViewController *weakSelf=self;
    dispatch_async(TKForeverUIQueue(), ^{
        NSError *failure=nil;
        [progress becomeCurrentWithPendingUnitCount:1];
        BOOL restored=TKAddonBackupRestore(name,addons,&failure);
        [progress resignCurrent];
        dispatch_async(dispatch_get_main_queue(), ^{
            TKWoWViewController *self=weakSelf; if(!self) return;
            [self endAddonProgress];
            if (restored) {
                WKLog("ui", @"addons restore: completed from the selected snapshot");
                [self presentMessage:WKLocalized(@"home.addons.restore.done.title")
                    message:WKLocalizedFormat(@"home.addons.restore.done.message",name)];
            } else {
                WKLog("ui", @"addons restore: failed: %@", failure.localizedDescription?:@"unknown reason");
                [self presentMessage:WKLocalized(@"home.addons.restore.failed.title")
                    message:failure.localizedDescription?:WKLocalized(@"home.addons.restore.failed.message")];
            }
        });
    });
}
- (UILabel *)startupStatusLabel { [self loadViewIfNeeded]; return _detailLabel; }
- (void)beginStartup {
    [self loadViewIfNeeded];
    [self prepareRenderProfileForStartup];
    // The game rewrites its own Config.wtf when it exits, so a Gamepad UI choice made before
    // the last session can be gone by now. The launcher's stored copy is the owner, and the
    // file is put back immediately before every start, whichever launch path this is.
    NSString *directory=[self foreverWorkingDirectory];
    if (directory) {
        NSError *error=nil;
        if (![TKForeverUI applyStoredGamepadUIInWorkingDirectory:directory error:&error])
            WKLog("ui", @"gamepad UI: not applied before start: %@", error.localizedDescription?:@"unknown reason");
    }
    [self cancel]; _starting=YES; _running=NO; _startupFailure=nil; _revealStartupStatus=YES;
    _detailLabel.text=WKLocalized(@"home.status.starting.detail");
    _diagnosticsButton.hidden=YES;
    [self render]; [_launchProgress start];
    [self.view layoutIfNeeded];
}
- (void)finishStartupWithMessage:(NSString *)message failed:(BOOL)failed {
    _starting=NO; _running=NO; _startupFailure=failed?message:nil;
    _revealStartupStatus=failed;
    [_launchProgress stop]; _diagnosticsButton.hidden=!failed;
    [self render];
    [self.view setNeedsLayout]; [self.view layoutIfNeeded];
}
// Called when the guest's own window appears. Until then the page says it is
// starting; from here the game is running, not loading.
- (void)guestDidStartRunning {
    if (!_starting || _running) return;
    _starting=NO; _running=YES;
    [_launchProgress stop];
    WKLog("ui", @"home: the game is running");
    [self render];
}
- (void)closeApp {
    WKLog("ui", @"home: closing the app at the user's request");
    exit(0);
}
- (void)diagnostics { if (self.showDiagnostics) self.showDiagnostics(); }
- (void)about {
    UIViewController *controller=[UIViewController new]; controller.title=WKLocalized(@"home.about.title");
    controller.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    UITextView *text=[UITextView new]; text.editable=NO;
    text.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody]; text.adjustsFontForContentSizeCategory=YES;
    text.textContainerInset=UIEdgeInsetsMake(20,20,20,20);
    text.accessibilityLanguage=WKLocalization.shared.languageCode;
    NSMutableString *credits=[WKLocalized(@"about.intro") mutableCopy];
    // Four documents, and which is which matters. This app is a fork that ships upstream's
    // code, so it carries its own licence and notice and it keeps theirs; they are told
    // apart by name, which is why ours are prefixed in the bundle. The first version
    // listed two names and quietly showed whatever it found, which was upstream's
    // documents under our attribution - and when nothing matched it showed nothing at
    // all, silently. The list itself lives beside the log line that reports it, so the two
    // cannot disagree, and a missing document says so on the page.
    for (NSArray<NSString *> *document in WKBundledDocuments()) {
        NSString *name=document[1];
        NSString *heading=WKLocalized(document[0]);
        NSString *path=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:name];
        NSString *notice=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        // The documents themselves are the licensors' words and are shown as they ship.
        if (notice) [credits appendFormat:@"\n\n———— %@ ————\n%@\n",heading,notice];
        else [credits appendFormat:@"\n\n———— %@ ————\n%@\n",heading,WKLocalizedFormat(@"about.documentMissing",name)];
    }
    text.text=credits; controller.view=text;
    [self.navigationController pushViewController:controller animated:YES];
}
@end
