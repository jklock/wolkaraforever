#pragma once
#include "TouchTrackpad.h"

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
NS_ASSUME_NONNULL_BEGIN
#endif

// Camera mode: touch the game directly, as for a game played with the mouse's
// right button. The pointer goes to a finger as it lands, so the game sees
// what is under it before any click. One finger that slides turns the camera:
// the right button goes down with the first movement iOS reports and is held
// until the finger lifts. It goes down at the anchor (the middle of the game's
// view) when one is set, not under the finger: a slide that happens to start
// on something of the game's interface (a quest list at the screen's edge)
// then turns the camera all the same and clicks nothing. One finger lifted
// without sliding right-clicks where it landed (attack, talk, loot). With
// `left` set (the on-screen Shift is held) one finger uses the left button
// where it is: a slide drags with it, the pointer under the finger (to move a
// spell or an item), and a tap left-clicks. Two fingers slide to scroll (zoom a
// camera) or tap for a left click between them. Pressing at the first movement
// rather than at touch-down keeps a two-finger gesture whose second finger
// lands a moment late from right-clicking first.
//
// iOS itself reports no movement for a finger that only taps, so there is
// almost no threshold here: AKTouchCameraSlop only covers a device that
// reports less than that. Motion is never held back and sent later in one
// piece; the start of a slide is eased in instead (AKTouchStart).
//
// Coordinates are UIKit points (y down) in the game's view. Besides the
// trackpad's actions, AKTrackpadPoint moves the pointer to (x, y).
typedef struct {
    unsigned fingers, peak;
    double x, y, originX, originY, reach, scrollX, scrollY;
    // pressed: the right button is held (a camera drag). held: the left
    // button is, in a drag that began with `left` set.
    bool pressed, blocked, lifting, held;
    AKTouchStart start;
    // Where a camera drag presses the right button; the caller sets it before
    // each update. Without one it presses where the pointer is (the finger).
    bool anchored;
    double anchorX, anchorY;
    // Set by the caller before each update: one finger uses the left button.
    bool left;
} AKTouchCamera;

// One finger nearer than this to where it landed has not slid yet.
#define AKTouchCameraSlop 3.0
// Two fingers nearer than this to where they landed tap; farther, they scroll.
#define AKTouchCameraTapSlop 8.0
void AKTouchCameraUpdate(AKTouchCamera *camera, unsigned fingers, double x, double y, double time,
                         AKTrackpadEmit emit, void *context);
// Release a held button and ignore the rest of the gesture until every finger lifts.
void AKTouchCameraCancel(AKTouchCamera *camera, AKTrackpadEmit emit, void *context);

#ifdef __OBJC__
// The direct touch camera, as one gesture that has a beginning, an end, and a rule for being
// taken away.
//
// Wolkara's established relative touch state machine turns finger
// centroids into a pointer, a drag or a scroll. What it cannot know is anything about this
// app's lifecycle, and that is what used to go wrong: a drag whose touch vanished - the panel
// opening over it, the app going away, a rotation, a physical controller arriving - stayed
// half-open, and the camera answered nothing until a whole new finger sequence had been lifted.
//
// This wraps that state machine and adds exactly three things, none of which change what a
// finger on the screen means:
//
//   1. A centroid jump larger than a quarter of the short side (never less than 96 pt) is not
//      motion: it is a new gesture. The old one is closed - its button released, once - and the
//      camera continues from the new point instead of being dragged across the screen by a
//      number that no thumb produced. A recentered pointer therefore cannot end a drag.
//   2. Crossing the tap threshold is said out loud, once per gesture, so a device log shows
//      whether a touch became motion (that is the line a double tap is refused by).
//   3. Every lifecycle exit has one way out: `AKTouchCameraReset` releases what the gesture was
//      holding and clears it completely, so the next touch is a camera drag immediately.
//
// It logs nothing else: no coordinates, no trail, no pointer position, and nothing about the
// game.

typedef struct AKTouchCameraGesture {
    AKWolkaraTrackpad pad;
    // The surface the centroid was measured on, in points. Only used for the jump limit.
    double width, height;
    // The tap threshold has been reported for this gesture.
    BOOL handedOff;
    // How many times the gesture has been started, so a late timer can be told apart from the
    // gesture it was started for.
    unsigned generation;
} AKTouchCameraGesture;

/// Close the gesture: what it held is released exactly once, and nothing of it is left behind.
/// `reason` is a bounded word for the log - "background", "resign", "resize", "teardown",
/// "settings", "controller", "keyboard", "cancelled". `emit` may be NULL when there is nothing
/// left to tell (teardown), and then nothing is emitted or logged.
void AKTouchCameraReset(AKTouchCameraGesture *camera, NSString *reason,
                        AKTrackpadEmit _Nullable emit, void *_Nullable context);

/// One frame of direct touch: the finger count and centroid UIKit reported. `surface` is the
/// size the centroid was measured in. Calls the platform state machine, and emits through
/// `emit` exactly as it does.
void AKWolkaraTouchCameraUpdate(AKTouchCameraGesture *camera, unsigned fingers, double x, double y,
                         double time, CGSize surface, AKTrackpadEmit emit, void *context);

/// The overlay's hold timer. Answers YES when this call is what started a drag (a press went
/// out), so the caller can log or react to it.
BOOL AKTouchCameraHold(AKTouchCameraGesture *camera, double time, AKTrackpadEmit emit, void *context);

/// Whether a gesture is in progress (any finger down, held or not).
BOOL AKTouchCameraIsActive(const AKTouchCameraGesture *camera);

NS_ASSUME_NONNULL_END
#endif
