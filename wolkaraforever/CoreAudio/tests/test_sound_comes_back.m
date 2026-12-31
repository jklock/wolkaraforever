// The game's sound after something else took the audio session (patch 0105).
//
// iOS stops the output unit and posts an interruption; the test does both to a running tone, then
// checks the AudioToolbox adapter starts it again: at once in front, on return otherwise, and never
// while the session is in use or after the game itself stopped the unit.
//
// Run in the simulator: wolkaraforever/tools/test_audio_sim.sh.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL %d: %s\n", __LINE__, #x); exit(1); } } while (0)
static BOOL allowed = YES;
static int restored;
__attribute__((used, visibility("default"))) BOOL TKWolkaraForeverRequestGamePlayback(void) {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    return [session setCategory:AVAudioSessionCategoryPlayback error:NULL] && [session setActive:YES error:NULL];
}
__attribute__((used, visibility("default"))) BOOL TKWolkaraForeverRestoreGamePlayback(void) {
    if (!allowed) return NO;
    restored++;
    return TKWolkaraForeverRequestGamePlayback();
}
static atomic_ullong rendered;
static OSStatus render(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus,
                       UInt32 frames, AudioBufferList *buffers) {
    for (UInt32 i = 0; i < buffers->mNumberBuffers; i++) memset(buffers->mBuffers[i].mData, 0, buffers->mBuffers[i].mDataByteSize);
    atomic_fetch_add(&rendered, frames);
    return 0;
}
static void letPass(double seconds) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static BOOL plays(void) { unsigned long long before = rendered; letPass(0.5); return rendered > before; }
static void post(NSString *name, NSDictionary *info) { [NSNotificationCenter.defaultCenter postNotificationName:name object:nil userInfo:info]; }
static AudioUnit unit;
static void interrupt(void) {
    static OSStatus (*stop)(AudioUnit);
    if (!stop) stop = (OSStatus (*)(AudioUnit))dlsym(dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", RTLD_NOW), "AudioOutputUnitStop");
    CHECK(stop && !stop(unit));
    CHECK(!plays());
    post(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeBegan)});
}
int main(void) { @autoreleasepool {
    AudioComponentDescription output = {kAudioUnitType_Output, 'ahal', kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &output);
    CHECK(component && !AudioComponentInstanceNew(component, &unit));
    AudioStreamBasicDescription format = {.mSampleRate = 48000, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, .mBytesPerPacket = 8, .mFramesPerPacket = 1,
        .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32};
    CHECK(!AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof format));
    AURenderCallbackStruct callback = {render, NULL};
    CHECK(!AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback));
    CHECK(!AudioUnitInitialize(unit) && !AudioOutputUnitStart(unit));
    CHECK(plays());
    // Nothing was lost: coming to the front changes nothing.
    post(@"UIApplicationDidBecomeActiveNotification", nil); letPass(0.2); CHECK(restored == 0);
    // Taken while in front, and no end announced.
    interrupt(); letPass(1.2); CHECK(restored == 1 && plays());
    // The session is in use, then free when the player returns.
    allowed = NO; interrupt(); letPass(1.2); CHECK(restored == 1 && !plays());
    allowed = YES; post(@"UIApplicationDidBecomeActiveNotification", nil); letPass(0.2); CHECK(restored == 2 && plays());
    // Taken in the background: left alone until the return.
    post(@"UIApplicationWillResignActiveNotification", nil); interrupt(); letPass(1.2); CHECK(restored == 2 && !plays());
    post(@"UIApplicationDidBecomeActiveNotification", nil); letPass(0.2); CHECK(restored == 3 && plays());
    // Stopped by the game: it stays stopped.
    CHECK(!AudioOutputUnitStop(unit));
    post(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeBegan)});
    post(@"UIApplicationDidBecomeActiveNotification", nil); letPass(1.2); CHECK(restored == 3 && !plays());
    AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit);
    puts("AUDIO_COMES_BACK_PASS: in front, on return, in use, and stopped by the game");
} return 0; }
