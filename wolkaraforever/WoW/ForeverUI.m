#import "ForeverUI.h"
#import "../App/WKLocalization.h"

NSErrorDomain const TKForeverUIErrorDomain = @"WolkaraForever.ForeverUI";
// The released Forever product. It was `wow_classic_beta` while the game was in
// beta; the rows, backups and Config.wtf rules are the same edition, and Battle.net
// now publishes it as `wowf` in `_forever_` (see Manifest.m).
NSString *const TKForeverUIEdition = @"wowf";

// A Config.wtf is a few kilobytes. Anything near this is not a config file, and
// reading it whole would be the wrong answer to a damaged one anyway.
static const NSUInteger TKForeverConfigLimit = 1024 * 1024;

static NSError *TKError(NSString *message) {
    return [NSError errorWithDomain:TKForeverUIErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSArray<NSString *> *TKTokens(NSString *line) {
    NSMutableArray<NSString *> *tokens = [NSMutableArray new];
    for (NSString *token in [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet])
        if (token.length) [tokens addObject:token];
    return tokens;
}

// The CVar name of a `SET name value` line, or nil for anything else. The name
// keeps its case; comparisons are case-insensitive, as the client's are.
static NSString *TKCVarName(NSString *line) {
    NSArray<NSString *> *tokens = TKTokens(line);
    if (tokens.count < 2 || ![tokens[0].uppercaseString isEqualToString:@"SET"]) return nil;
    return tokens[1];
}

// The value of a `SET name value` line with quotes removed, or nil.
static NSString *TKCVarValue(NSString *line) {
    NSArray<NSString *> *tokens = TKTokens(line);
    if (tokens.count < 3) return nil;
    NSString *value = tokens[2];
    if (value.length >= 2 && [value hasPrefix:@"\""] && [value hasSuffix:@"\""])
        value = [value substringWithRange:NSMakeRange(1, value.length - 2)];
    return value;
}

static BOOL TKNameIs(NSString *name, NSString *expected) {
    return name && [name caseInsensitiveCompare:expected] == NSOrderedSame;
}

// The Forever graphics/display CVars a reset removes.
//
// This is an explicit list, not a prefix rule: the client owns far more
// settings than these, and a reset must never guess. Everything else - account,
// portal, locale, audio, UI, input, controller (GamePad*), cache, bindings,
// SavedVariables and any setting not named here - survives untouched. A CVar
// this list misses is preserved rather than guessed at, which is the safe way to
// be incomplete.
NSSet<NSString *> *TKForeverUIGraphicsCVars(void) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[
            // Display and renderer
            @"gxAdapter", @"gxApi", @"gxColorBits", @"gxDepthBits", @"gxCursor",
            @"gxFixLag", @"gxForegroundFPS", @"gxBackgroundFPS", @"gxFullscreenResolution",
            @"gxMaximize", @"gxMaxFrameLatency", @"gxMonitor", @"gxMSAA", @"gxMultisample",
            @"gxMultisampleQuality", @"gxRefresh", @"gxResolution", @"gxScreenshotFormat",
            @"gxTextureCacheSize", @"gxTripleBuffer", @"gxVSync", @"gxWindow",
            @"gxWindowedResolution",
            // Graphics quality
            @"graphicsQuality", @"graphicsTextureResolution", @"graphicsSpellDensity",
            @"graphicsViewDistance", @"graphicsGroundClutter", @"graphicsLiquidDetail",
            @"graphicsSunshafts", @"graphicsParticleDensity", @"graphicsShadowQuality",
            @"graphicsSSAO", @"graphicsDepthEffects", @"graphicsOutlineMode",
            @"graphicsComputeEffects", @"graphicsReflectionQuality", @"graphicsTextureFiltering",
            @"graphicsProjectedTextures", @"graphicsEnvironmentDetail", @"graphicsTripleBuffering",
            @"graphicsMSAA", @"graphicsResampleQuality", @"graphicsGammaAdjustment",
            @"graphicsContrast", @"graphicsBrightness", @"graphicsRaidFramerate",
            // Render scale and the frame cap this app writes for a sustained rate
            @"renderScale", @"vsync",
        ]];
    });
    return set;
}

static BOOL TKInside(NSString *root, NSString *candidate) {
    NSString *canonicalRoot = [root stringByResolvingSymlinksInPath].stringByStandardizingPath;
    NSString *canonicalPath = [candidate stringByResolvingSymlinksInPath].stringByStandardizingPath;
    return [canonicalPath isEqualToString:canonicalRoot] ||
           [canonicalPath hasPrefix:[canonicalRoot stringByAppendingString:@"/"]];
}

static NSString *TKReadConfig(NSString *path, NSError **error) {
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:error];
    if (!data) return nil;
    if (data.length > TKForeverConfigLimit) {
        if (error) *error = TKError(WKLocalized(@"forever.error.configTooLarge"));
        return nil;
    }
    // Latin-1 maps every byte to one character, so splitting into lines and
    // joining them again reproduces the file byte for byte - including line
    // endings, comments and settings this code does not understand.
    NSString *text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    if (!text) {
        if (error) *error = TKError(WKLocalized(@"forever.error.configNotText"));
        return nil;
    }
    return text;
}

static BOOL TKWriteConfig(NSString *path, NSString *text, NSError **error) {
    NSData *data = [text dataUsingEncoding:NSISOLatin1StringEncoding];
    if (!data) {
        if (error) *error = TKError(WKLocalized(@"forever.error.configNotWritable"));
        return NO;
    }
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

@implementation TKForeverUI

+ (nullable NSString *)wtfDirectoryInWorkingDirectory:(NSString *)directory
                                               create:(BOOL)create
                                                error:(NSError **)error {
    if (!directory.length) {
        if (error) *error = TKError(WKLocalized(@"forever.error.noWorkingFolder"));
        return nil;
    }
    BOOL isDirectory = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:directory isDirectory:&isDirectory] || !isDirectory) {
        if (error) *error = TKError(WKLocalized(@"forever.error.workingFolderMissing"));
        return nil;
    }
    NSString *wtf = [directory stringByAppendingPathComponent:@"WTF"];
    if (!TKInside(directory, wtf)) {
        if (error) *error = TKError(WKLocalized(@"forever.error.wtfOutside"));
        return nil;
    }
    if (![NSFileManager.defaultManager fileExistsAtPath:wtf]) {
        if (!create) {
            if (error) *error = TKError(WKLocalized(@"forever.error.wtfMissing"));
            return nil;
        }
        NSError *failure = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:wtf withIntermediateDirectories:NO
                                                      attributes:nil error:&failure]) {
            if (error) *error = failure ?: TKError(WKLocalized(@"forever.error.wtfCreate"));
            return nil;
        }
    }
    return wtf;
}

+ (BOOL)enableGamepadInWorkingDirectory:(NSString *)directory error:(NSError **)error {
    return [self setGamepad:YES inWorkingDirectory:directory error:error];
}

NSString *const TKForeverUIGamepadDefaultsKey = @"WolkaraForeverGamepadUI";

+ (NSDictionary<NSString *, NSString *> *)gamepadUICVarsEnabled:(BOOL)enabled {
    // Measured on the iPad on 2026-11-22. The client's own Config.wtf carries its GamePad*
    // settings - the camera pitch and yaw speeds, the back-pedal threshold, the combat
    // face-movement angle - and no enable flag at all: the flag is the one line the client
    // drops when it rewrites the file on exit. So exactly one assignment is ours, the master
    // switch. The four the client wrote are its own settings and are never touched here.
    return @{ @"GamePadEnable": enabled ? @"1" : @"0" };
}

+ (BOOL)storedGamepadUI {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:TKForeverUIGamepadDefaultsKey];
    return [stored isKindOfClass:NSNumber.class] ? [stored boolValue] : NO;
}

+ (void)setStoredGamepadUI:(BOOL)enabled {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:TKForeverUIGamepadDefaultsKey];
}

+ (BOOL)setGamepadUI:(BOOL)enabled inWorkingDirectory:(NSString *)directory error:(NSError **)error {
    if (![self setCVars:[self gamepadUICVarsEnabled:enabled] inWorkingDirectory:directory error:error]) return NO;
    [self setStoredGamepadUI:enabled];
    return YES;
}

+ (BOOL)applyStoredGamepadUIInWorkingDirectory:(NSString *)directory error:(NSError **)error {
    return [self setCVars:[self gamepadUICVarsEnabled:self.storedGamepadUI]
        inWorkingDirectory:directory error:error];
}

+ (BOOL)setGamepad:(BOOL)enabled inWorkingDirectory:(NSString *)directory error:(NSError **)error {
    NSString *wtf = [self wtfDirectoryInWorkingDirectory:directory create:YES error:error];
    if (!wtf) return NO;
    NSString *path = [wtf stringByAppendingPathComponent:@"Config.wtf"];
    if (!TKInside(directory, path)) {
        if (error) *error = TKError(WKLocalized(@"forever.error.configOutside"));
        return NO;
    }

    NSString *text = nil;
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
        text = TKReadConfig(path, error);
        if (!text) return NO;
    } else {
        // Absent config: create the one bounded document this action needs.
        text = @"";
    }

    NSMutableArray<NSString *> *kept = [NSMutableArray new];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (TKNameIs(TKCVarName(line), @"GamePadEnable")) continue;
        [kept addObject:line];
    }
    NSString *value = enabled ? @"1" : @"0";
    NSString *normalised = [kept componentsJoinedByString:@"\n"];
    if (normalised.length && ![normalised hasSuffix:@"\n"]) normalised = [normalised stringByAppendingString:@"\n"];
    normalised = [normalised stringByAppendingString:[NSString stringWithFormat:@"SET GamePadEnable \"%@\"\n", value]];

    if (!TKWriteConfig(path, normalised, error)) return NO;

    // Re-read rather than trust the write: exactly one assignment, the value asked for.
    NSError *rereadError = nil;
    NSString *written = TKReadConfig(path, &rereadError);
    if (!written) {
        if (error) *error = rereadError;
        return NO;
    }
    NSUInteger assignments = 0;
    BOOL stored = NO;
    for (NSString *line in [written componentsSeparatedByString:@"\n"]) {
        if (!TKNameIs(TKCVarName(line), @"GamePadEnable")) continue;
        assignments++;
        stored = [TKCVarValue(line) isEqualToString:value];
    }
    if (assignments != 1 || !stored) {
        if (error) *error = TKError(WKLocalized(@"forever.error.gamepadStore"));
        return NO;
    }
    return YES;
}

+ (BOOL)setCVars:(NSDictionary<NSString *, NSString *> *)values
inWorkingDirectory:(NSString *)directory
           error:(NSError **)error {
    if (values.count == 0) return YES;
    NSString *wtf = [self wtfDirectoryInWorkingDirectory:directory create:YES error:error];
    if (!wtf) return NO;
    NSString *path = [wtf stringByAppendingPathComponent:@"Config.wtf"];
    if (!TKInside(directory, path)) {
        if (error) *error = TKError(WKLocalized(@"forever.error.configOutside"));
        return NO;
    }
    // A name that is not a bare CVar name would write a line the client cannot
    // read, which fails silently. Refuse it here instead.
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (NSString *name in values) {
        if (name.length == 0 || [name rangeOfCharacterFromSet:space].location != NSNotFound ||
            [name rangeOfString:@"\""].location != NSNotFound) {
            if (error) *error = TKError(WKLocalized(@"forever.error.settingName"));
            return NO;
        }
        NSString *value = values[name];
        if ([value rangeOfCharacterFromSet:space].location != NSNotFound ||
            [value rangeOfString:@"\""].location != NSNotFound) {
            if (error) *error = TKError(WKLocalized(@"forever.error.settingValue"));
            return NO;
        }
    }

    NSString *text = nil;
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
        text = TKReadConfig(path, error);
        if (!text) return NO;
    } else {
        text = @"";
    }

    NSMutableArray<NSString *> *kept = [NSMutableArray new];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSString *name = TKCVarName(line);
        BOOL replace = NO;
        if (name) for (NSString *wanted in values) if (TKNameIs(name, wanted)) { replace = YES; break; }
        if (!replace) [kept addObject:line];
    }
    NSString *normalised = [kept componentsJoinedByString:@"\n"];
    if (normalised.length && ![normalised hasSuffix:@"\n"]) normalised = [normalised stringByAppendingString:@"\n"];
    for (NSString *name in [values.allKeys sortedArrayUsingSelector:@selector(compare:)])
        normalised = [normalised stringByAppendingString:
            [NSString stringWithFormat:@"SET %@ \"%@\"\n", name, values[name]]];

    if (!TKWriteConfig(path, normalised, error)) return NO;

    // Re-read rather than trust the write: one assignment per name, right value.
    NSError *rereadError = nil;
    NSString *written = TKReadConfig(path, &rereadError);
    if (!written) {
        if (error) *error = rereadError;
        return NO;
    }
    for (NSString *wanted in values) {
        NSUInteger assignments = 0;
        BOOL stored = NO;
        for (NSString *line in [written componentsSeparatedByString:@"\n"]) {
            if (!TKNameIs(TKCVarName(line), wanted)) continue;
            assignments++;
            stored = [TKCVarValue(line) isEqualToString:values[wanted]];
        }
        if (assignments != 1 || !stored) {
            if (error) *error = TKError(WKLocalized(@"forever.error.settingStore"));
            return NO;
        }
    }
    return YES;
}

+ (NSDictionary<NSString *, NSString *> *)performancePreset {
    // The client's own CVars. 0.75 is a starting point measured on this device;
    // the number that holds a frame under 16.7 ms is what the device test is for,
    // and changing it is changing this constant.
    return @{
        @"renderScale": @"0.75",        // internal render resolution, native is 1.0
        @"gxForegroundFPS": @"60",      // never render faster than the panel presents
        @"gxBackgroundFPS": @"30",      // and not at full rate when it is not visible
        @"vsync": @"1",
    };
}

+ (BOOL)applyPerformancePresetInWorkingDirectory:(NSString *)directory error:(NSError **)error {
    return [self setCVars:self.performancePreset inWorkingDirectory:directory error:error];
}

+ (BOOL)setLocale:(NSString *)locale inWorkingDirectory:(NSString *)directory error:(NSError **)error {
    static NSSet<NSString *> *supported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        supported = [NSSet setWithArray:@[@"enUS", @"esES", @"deDE", @"frFR", @"itIT",
                                            @"esMX", @"ptBR", @"ruRU", @"koKR", @"zhTW", @"zhCN"]];
    });
    if (![supported containsObject:locale]) {
        if (error) *error = TKError(WKLocalized(@"forever.error.unsupportedLanguage"));
        return NO;
    }
    return [self setCVars:@{@"textLocale": locale, @"audioLocale": locale}
  inWorkingDirectory:directory error:error];
}

+ (BOOL)setRegion:(NSString *)region inWorkingDirectory:(NSString *)directory error:(NSError **)error {
    static NSSet<NSString *> *supported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        supported = [NSSet setWithArray:@[@"eu", @"us", @"kr", @"tw", @"cn"]];
    });
    NSString *normalised = region.lowercaseString;
    if (![supported containsObject:normalised]) {
        if (error) *error = TKError(WKLocalized(@"forever.error.unsupportedRegion"));
        return NO;
    }
    return [self setCVars:@{@"portal": normalised.uppercaseString}
  inWorkingDirectory:directory error:error];
}

+ (BOOL)gamepadEnabledInWorkingDirectory:(NSString *)directory {    NSError *error = nil;
    NSString *wtf = [self wtfDirectoryInWorkingDirectory:directory create:NO error:&error];
    if (!wtf) return NO;
    NSString *path = [wtf stringByAppendingPathComponent:@"Config.wtf"];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return NO;
    NSString *text = TKReadConfig(path, NULL);
    if (!text) return NO;
    NSUInteger assignments = 0;
    BOOL enabled = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!TKNameIs(TKCVarName(line), @"GamePadEnable")) continue;
        assignments++;
        enabled = [TKCVarValue(line) isEqualToString:@"1"];
    }
    return assignments == 1 && enabled;
}

+ (NSArray<NSString *> *)gameAccountsInWorkingDirectory:(NSString *)directory {
    NSString *wtf = [self wtfDirectoryInWorkingDirectory:directory create:NO error:nil];
    NSString *text = wtf ? TKReadConfig([wtf stringByAppendingPathComponent:@"Config.wtf"], NULL) : nil;
    NSMutableOrderedSet<NSString *> *accounts = [NSMutableOrderedSet new];
    // Every kind of line ending: a file copied from Windows has a return before each newline.
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!TKNameIs(TKCVarName(line), @"accountList")) continue;
        for (NSString *entry in [TKCVarValue(line) componentsSeparatedByString:@"|"]) {
            NSString *name = [entry hasPrefix:@"!"] ? [entry substringFromIndex:1] : entry;
            if (name.length && name.length <= 32) [accounts addObject:name];
        }
    }
    return accounts.array;
}

+ (BOOL)resetGraphicsInWorkingDirectory:(NSString *)directory error:(NSError **)error {
    NSString *wtf = [self wtfDirectoryInWorkingDirectory:directory create:NO error:error];
    if (!wtf) return NO;
    NSString *path = [wtf stringByAppendingPathComponent:@"Config.wtf"];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return YES;   // nothing to reset
    NSString *text = TKReadConfig(path, error);
    if (!text) return NO;
    NSSet<NSString *> *graphics = TKForeverUIGraphicsCVars();
    NSMutableArray<NSString *> *kept = [NSMutableArray new];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSString *name = TKCVarName(line);
        BOOL remove = NO;
        if (name) for (NSString *cvar in graphics) if (TKNameIs(name, cvar)) { remove = YES; break; }
        if (!remove) [kept addObject:line];
    }
    NSString *reset = [kept componentsJoinedByString:@"\n"];
    if ([reset isEqualToString:text]) return YES;
    return TKWriteConfig(path, reset, error);
}

#pragma mark - Archive bridge

static Class TKArchiveClass(NSError **error) {
    Class archive = NSClassFromString(@"TKForeverUIArchive");
    if (!archive) {
        if (error) *error = TKError(WKLocalized(@"forever.error.noBackupComponent"));
        return Nil;
    }
    return archive;
}

+ (nullable NSString *)createUIBackupInWorkingDirectory:(NSString *)directory
                                               edition:(NSString *)edition
                                                 error:(NSError **)error {
    SEL selector = @selector(createBackupInWorkingDirectory:edition:error:);
    Class archive = TKArchiveClass(error);
    if (!archive || ![archive respondsToSelector:selector]) {
        if (archive && error) *error = TKError(WKLocalized(@"forever.error.backupComponent"));
        return nil;
    }
    IMP implementation = [archive methodForSelector:selector];
    return ((NSString *(*)(id, SEL, NSString *, NSString *, NSError **))implementation)(archive, selector, directory, edition, error);
}

+ (nullable NSString *)newestUIBackupInWorkingDirectory:(NSString *)directory
                                                  error:(NSError **)error {
    SEL selector = @selector(newestBackupInWorkingDirectory:error:);
    Class archive = TKArchiveClass(error);
    if (!archive || ![archive respondsToSelector:selector]) {
        if (archive && error) *error = TKError(WKLocalized(@"forever.error.backupComponent"));
        return nil;
    }
    IMP implementation = [archive methodForSelector:selector];
    return ((NSString *(*)(id, SEL, NSString *, NSError **))implementation)(archive, selector, directory, error);
}

+ (BOOL)restoreUIBackupNamed:(NSString *)name
          inWorkingDirectory:(NSString *)directory
                     edition:(NSString *)edition
                       error:(NSError **)error {
    SEL selector = @selector(restoreBackupNamed:inWorkingDirectory:edition:error:);
    Class archive = TKArchiveClass(error);
    if (!archive || ![archive respondsToSelector:selector]) {
        if (archive && error) *error = TKError(WKLocalized(@"forever.error.backupComponent"));
        return NO;
    }
    IMP implementation = [archive methodForSelector:selector];
    return ((BOOL (*)(id, SEL, NSString *, NSString *, NSString *, NSError **))implementation)(
        archive, selector, name, directory, edition, error);
}

+ (BOOL)recoverInterruptedRestoreInWorkingDirectory:(NSString *)directory
                                             error:(NSError **)error {
    SEL selector = @selector(recoverInterruptedRestoreInWorkingDirectory:error:);
    Class archive = TKArchiveClass(error);
    if (!archive || ![archive respondsToSelector:selector]) {
        if (archive && error) *error = TKError(WKLocalized(@"forever.error.backupComponent"));
        return NO;
    }
    IMP implementation = [archive methodForSelector:selector];
    return ((BOOL (*)(id, SEL, NSString *, NSError **))implementation)(archive, selector, directory, error);
}

@end
