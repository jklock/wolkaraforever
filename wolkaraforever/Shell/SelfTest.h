// WolkaraForever: the checks the app can run on the device by itself.
//
// The device matrix can install the app, launch it, read its log and stop it, but it cannot
// press a button on a pad or speak into the microphone - so those paths were written off as
// "needs a person". This is the alternative: the app drives its own code, the same way the
// simulator fixtures stand in for a controller and a recogniser, and reports what happened in
// its own log, which is where the matrix reads it.
//
// What it exercises is WolkaraForever's own code - the input router, the settings, the dictation state
// machine and the real audio session. It never touches a running application, never presses
// anything in the game, and cannot be reached from the UI: it runs only when the app is
// launched with `--selftest=<name>`. Every stored setting it changes it puts back, including
// the user's own mappings, and it says so in the log when it is done.
//
// This is the product's own answer to "are we running every test we can". A build shipped
// without it would have to ask a person to press a pad button to prove the mapper works; with
// it, the same claim is a line in the device matrix.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The names `--selftest=` accepts. An unknown name fails, so a typo in the matrix cannot look
// like a pass.
extern NSString *const AKSelfTestInput;
extern NSString *const AKSelfTestVoice;
/// A bare recorder, opened the way Apple documents it, with none of the app's audio code in the path.
extern NSString *const AKSelfTestMic;
/// The object the touch controls registered as the game's text input, asked what it is. It
/// reads nothing from the game and types nothing; run it with `--local-game-startup`, because
/// the target exists only once the guest has started.
extern NSString *const AKSelfTestDictationTarget;
/// The home page's Forever rows, against the installation actually on the device: backup,
/// reset, restore and the gamepad write, each undone before the check finishes. It leaves the
/// user's UI as it found it (the restore at the end is the proof), and enables the performance
/// overlay so the in-game HUD can be seen; `forever-ui-clean` turns that back off.
extern NSString *const AKSelfTestForeverUI;
extern NSString *const AKSelfTestForeverUIClean;
/// The home page's own Render profile row, pressed on the installed build. It opens the sheet
/// and stops there: choosing a profile writes the user's graphics settings, which is what
/// `forever-ui` covers. What this proves is the thing no other check could - that pressing the
/// row does not terminate the app. It used to: the row built a sheet with its own Cancel and
/// handed it to a presenter that adds another, and UIKit raises on the second one.
extern NSString *const AKSelfTestRenderProfile;
/// The CurseForge key in this device's Keychain and the page it feeds: the key's shape, and
/// that the authenticated search answers with artwork, author, category and a file for the
/// game version the browser asks for. It reads nothing from the game and changes nothing.
extern NSString *const AKSelfTestCurseForge;
/// The recogniser alone, over Documents/dictation-probe.wav: a known sentence, run through the
/// exact request the app uses, on device. This is the only check that proves words come back
/// without a person speaking into the microphone.
extern NSString *const AKSelfTestSpeechFile;

/// The Add-ons page, built and laid out on the device against a temporary directory. It
/// proves the page's own controls exist and that nothing is drawn outside the list; it reads
/// and writes nothing of the user's.
extern NSString *const AKSelfTestAddonsPage;
/// The provider reads, using the CurseForge key this app already has in its Keychain: Discover's
/// sections, Browse's first page, and the project row drawn from it. It writes nothing, installs
/// nothing, and never logs, echoes or copies the key; with no key saved it fails one check and
/// stops.
extern NSString *const AKSelfTestProvider;

/// The pointer-latency counters, printed as one line each and then cleared. This is what the
/// three pointer sweeps read; the counters are aggregation-only, so this is the only place the
/// numbers are written down.
extern NSString *const AKSelfTestLatency;

/// English and German on the live home page: the strings, the choice, and that a page that is
/// already up rewrites its words without a relaunch. It puts the user's own choice back.
extern NSString *const AKSelfTestLanguage;

/// Every control on the home page, pressed on the installed build: each press is followed by the
/// outcome it must produce (a sheet, a page, or the page still up) and by a screenshot in
/// Documents/qa/. It changes no setting; it names in its own log the controls it does not press
/// and the check that owns each of them. `pilot.sh controls` copies the pictures off the device.
extern NSString *const AKSelfTestControls;

/// Simulator-only: present the shipping startup and closing windows without preparing a
/// guest, opening the user's library or contacting a provider. An empty temporary library
/// supplies the public launcher's presentation only. The fixture app ends itself.
extern NSString *const AKSelfTestHostPresentation;

// Runs one self-test and logs the verdict the matrix greps:
//   selftest: <name> PASS <passed>/<total> checks (<what was exercised>)
//   selftest: <name> FAIL <passed>/<total> checks: <the first thing that was wrong>
// The speech test finishes off the main thread - see SelfTest.m for why that is not optional -
// so the verdict is the return value only for the checks that finish synchronously. Read the
// line, not the return.
void AKRunSelfTest(NSString *name);

// The name asked for on the command line, or nil. `--selftest=input` and `--selftest input`
// are both accepted.
NSString *_Nullable AKSelfTestRequestedFromArguments(NSArray<NSString *> *arguments);

NS_ASSUME_NONNULL_END
