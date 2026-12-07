#import <UIKit/UIKit.h>
#import "ChatComposer.h"
#import "TouchTextBridge.h"

// Posted when the user chose to close WolkaraForever from the game's toolbar. Shell/main.m observes
// it, flushes what the session owns and ends the process. By name on the shell's side,
// because this module is built into a dylib the shell does not link against.
extern NSNotificationName const AKTouchCloseAppNotification;  // "AKTouchCloseAppNotification"
// Posted when the user presses the microphone key on the layer's own keyboard. The voice
// module owns what listening means, and the shell is the only place that links both, so the
// key asks rather than reaches: Shell/main.m observes this and toggles dictation.
extern NSNotificationName const AKTouchDictationToggleNotification;  // "AKTouchDictationToggleNotification"
// Posted when the guest asks for the draft keyboard - the AppKit adapter's
// dictation trigger, a key combination the game itself never sees.
extern NSNotificationName const AKTouchKeyboardRequestNotification;
// Posted with the controls as the object, when they are created. They are the layer's
// UIKeyInput, so they are what reaches the guest; Shell/main.m observes it and hands the
// view to dictation, which types into that view and nowhere else. The draft editor is not
// announced: it is ours, and it cannot reach the game. Kept as a notification because
// this module and the voice module cannot include each other without spelling out the
// prepared tree's layout.
extern NSNotificationName const AKTouchGameTextInputDidAppearNotification;
// Posted when the draft editor's composed text commits or is cancelled, so the app can record
// the bounded `keyboard-dictation: composition.commit|cancel` event. The userInfo carries
// AKTouchDraftCompositionPhaseKey only: never the text, the marked range, or anything derived
// from them. The draft editor is ours and cannot reach the guest, so this says what a person
// did with it without saying what they wrote.
extern NSNotificationName const AKTouchDraftCompositionDidChangeNotification;
extern NSString *const AKTouchDraftCompositionPhaseKey;   // "phase"
// The two values the phase key carries.
extern NSString *const AKTouchDraftCompositionCommit;
extern NSString *const AKTouchDraftCompositionCancel;

// The recogniser's language, chosen from the draft composer's own row. The adapter is a dylib
// that cannot reach the voice module, so it asks and is answered: the request carries the
// stored spelling (`system`, `en-US`, `de-DE`, `fr-FR`, `es-ES`) under
// AKTouchSpeechLanguageStoredKey, and the answer carries the value now in force. Choosing a
// language sends no key and no text - it is recognition configuration, not input.
extern NSNotificationName const AKTouchSpeechLanguageRequestNotification;
extern NSNotificationName const AKTouchSpeechLanguageDidChangeNotification;
extern NSString *const AKTouchSpeechLanguageStoredKey;   // "stored"
// Whether the controls are wanted at all. The platform's install path asks this
// before adding them, and the launcher's On-Screen Controls switch stores its
// choice under this key.
extern NSString *const AKTouchControlsDefaultsKey;   // "AKTouchControls"

// Tolkara's optional raw-physical-mouse preferences. With no choice, leave the
// iPadOS pointer alone. Neither is a replacement for Wolkara's camera sensitivity.
extern NSString *const AKPointerAccelerationDefaultsKey;
extern NSString *const AKPointerSpeedDefaultsKey;
BOOL AKPointerAccelerationEnabled(void);
double AKPointerSpeed(void);

// The saved game password, and only under the launcher's experimental Battle.net login. The
// launcher owns the Keychain item and the setting (WoW/BattleNetSavedPassword.h); this library owns
// the key on the keyboard's row and asks, which is why not one Keychain call is compiled in here.
//   App -> adapter: may the key be offered? `AKTouchSavedPasswordEnabledKey` is an NSNumber.
//   Posted at startup, after every change, and when the setting is flipped, so the key follows it.
//   Adapter -> app: the player tapped the key. `AKTouchSavedPasswordReplyKey` is a
//   void(^)(NSString *password) the app calls with the password, or with nil when none is kept (or
//   the setting is off) - and the keyboard then offers to save one. Never posted with the value.
//   Adapter -> app: the player confirmed the save prompt. `AKTouchSavedPasswordValueKey` is the
//   password they typed; `AKTouchSavedPasswordReplyKey` is a void(^)(BOOL stored).
//   Adapter -> app: the player asked to forget it. The app deletes the item and answers nothing.
extern NSNotificationName const AKTouchSavedPasswordAvailabilityNotification;  // "AKTouchSavedPasswordAvailability"
extern NSNotificationName const AKTouchSavedPasswordReadRequestNotification;   // "AKTouchSavedPasswordReadRequest"
extern NSNotificationName const AKTouchSavedPasswordStoreRequestNotification;  // "AKTouchSavedPasswordStoreRequest"
extern NSNotificationName const AKTouchSavedPasswordForgetRequestNotification; // "AKTouchSavedPasswordForgetRequest"
extern NSString *const AKTouchSavedPasswordEnabledKey;   // "enabled"
extern NSString *const AKTouchSavedPasswordReplyKey;     // "reply"
extern NSString *const AKTouchSavedPasswordValueKey;     // "password"

// The Composer's two crossings, and the reason they exist: the Composer itself is compiled
// into this compatibility library, while the microphone and the mapped button are the app's.
// Both directions are a notification by name, exactly like the dictation ones above - the
// adapter is a signed dylib the app does not link, so a call cannot exist.
//
// App -> adapter: open the Composer. `AKChatComposerSourceKey` carries an
// `AKChatComposerSource` as an NSNumber. The shell posts it for a mapped button; this library
// posts it for the two entries it owns - the card's microphone (the toolbar's) and the layer
// keyboard's microphone key - and reads all of them.
extern NSNotificationName const AKChatComposerOpenNotification;   // "AKChatComposerOpen"
extern NSString *const AKChatComposerSourceKey;                   // "source"
// "began" or "ended", for a hold-style mapped button: the press opens and starts listening,
// the release stops listening and leaves the words in the draft. Absent means "began".
extern NSString *const AKChatComposerPhaseKey;                    // "phase"
// Adapter -> app: start or abandon capture for a generation. `AKChatComposerActionKey` is
// "begin" or "cancel"; `AKChatComposerGenerationKey` is the Composer's generation. Which
// dictation call answers each action is the app's decision, not this library's.
extern NSNotificationName const AKChatComposerVoiceRequestNotification;  // "AKChatComposerVoiceRequest"
extern NSString *const AKChatComposerActionKey;                          // "action"
extern NSString *const AKChatComposerGenerationKey;                      // "generation"
// App -> adapter: what the recogniser said. `AKChatComposerEventKey` is "draft", "final",
// "failure" or "stopped"; `AKChatComposerTextKey` is the words and is never logged;
// `AKChatComposerReasonKey` is a diagnostic phrase. Every event carries the generation it
// belongs to, and the Composer drops the ones that are no longer in force.
extern NSNotificationName const AKChatComposerVoiceEventNotification;   // "AKChatComposerVoiceEvent"
extern NSString *const AKChatComposerEventKey;                          // "event"
extern NSString *const AKChatComposerTextKey;                           // "text"
extern NSString *const AKChatComposerReasonKey;                         // "reason"
// Adapter -> app: what actually happened when the Composer was asked to open. `AKChatComposer-
// OutcomeKey` is "opened", "refused" or "classic-direct", and the source is the one that asked.
// Posted synchronously from the handler, which is what lets the shell report the interval from
// the pad's callback to the Composer's own state being updated - the boundary the performance
// contract names - instead of guessing at it from outside.
extern NSNotificationName const AKChatComposerOpenResultNotification;   // "AKChatComposerOpenResult"
extern NSString *const AKChatComposerOutcomeKey;                        // "outcome"

// The identifier a destination chip carries, so a fixture (or a VoiceOver user) can name it.
#define AKChatComposerDestinationIdentifierFormat "wolkaraforever.composer.destination.%@"
// iPad touch (the input path): lets go of everything the TouchPlay layer can hold - every button's key (Jump and Dive
// up, a half-full hold ring cancelled with no hold key sent, an aimed spell stopped with Interact's stop key),
// the walk stick (keys up, centred, hidden, auto-run off), the host's world gesture (mouse buttons up) and the
// text keyboard. Called when the app is about to leave the screen (WillResignActive, DidEnterBackground); the
// same call can be made by anything else that needs a clean slate. Nothing outside iPad touch is touched.
extern void AKTouchReleaseEverything(void);

@protocol AKTouchControlsDelegate <NSObject>
- (void)touchMoveBy:(CGPoint)delta;
- (void)touchScrollBy:(CGPoint)delta;
- (void)touchButton:(unsigned)button pressed:(BOOL)pressed;
- (void)touchInsertText:(NSString *)text;
- (void)touchSpecialKey:(unsigned short)code characters:(NSString *)characters;
- (void)touchTrackpadChanged:(BOOL)enabled;
// Optional: a host with no draft panel, no gamepad and no settings of ours leaves
// these out, and the class asks before calling them. The adapter's older host
// implements the six above and nothing more.
@optional
// Explicit user-requested replacement of the focused field; no text is read.
- (void)touchReplaceText:(NSString *)text;
- (void)touchKeyboardVisibilityChanged:(BOOL)visible;
- (void)touchGamepadPreferenceChanged:(BOOL)enabled;
- (void)touchControlSettings;
// One key pressed or released, held as long as a control is (patch 0059).
- (void)touchKey:(unsigned short)code characters:(NSString *)characters pressed:(BOOL)pressed;
@end

// Toolbar above the guest layer, with a separate native draft panel above
// the keyboard. The host supplies direct touches; hardware mouse is unchanged.
@interface AKTouchControls : UIView <UIKeyInput, AKChatTextTarget>
// On unless the launcher's switch stored otherwise: this product wants the
// toolbar wherever it runs, not only where the platform's default places it.
@property (class, nonatomic, readonly) BOOL enabled;
@property (nonatomic, weak) id<AKTouchControlsDelegate> delegate;
@property (nonatomic) BOOL trackpadEnabled;
@property (nonatomic, readonly) BOOL gamepadEnabled;
@property (nonatomic, readonly) BOOL configuring;
- (void)setGamepadVisible:(BOOL)visible;
// Whether a keyboard of the layer's is up: the chat composer, or (iPad touch) the password field.
@property (nonatomic, readonly) BOOL keyboardVisible;
// What that keyboard is for: Chat (the composer), Password or Username (iPad touch's bridge), None.
@property (nonatomic, readonly) AKTextKind textKind;
- (void)processTouches:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event;
- (void)cancelTouches;
- (void)toggleKeyboard;
- (void)dismissKeyboard;
// What dictation sends the object it was told is the game's text input. Declared here
// because the announcement above promises them: both go straight to the delegate, which
// is what turns words into the guest's key events.
- (void)touchInsertText:(NSString *)text;
- (void)touchSpecialKey:(unsigned short)code characters:(NSString *)characters;

// Open the Composer from one of this library's own controls. A mapped button arrives as the
// notification above and lands here too, so every entry path is one method.
- (void)openChatComposerFromSource:(AKChatComposerSource)source;
@end
