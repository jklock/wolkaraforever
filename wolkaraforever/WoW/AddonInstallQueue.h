#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

// Every add-on being downloaded or installed, for as long as the app runs.
//
// It belongs to no page, so closing the Add-On Manager loses nothing. Two archives download at a
// time; one installs at a time, because the store lets only one change the add-on folder. Used
// from the main queue only.
typedef NS_ENUM(NSInteger, TKAddonJobState) {
    TKAddonJobWaiting, TKAddonJobDownloading, TKAddonJobInstalling, TKAddonJobFailed,
};
// How much of a job's ring is the download; the rest is the install.
FOUNDATION_EXPORT const double TKAddonJobDownloadShare;
// Posted on the main queue when a job is added, removed or changes state, and at most ten times a
// second while one only moves forward.
FOUNDATION_EXPORT NSNotificationName const TKAddonInstallQueueDidChangeNotification;

typedef void (^TKAddonJobRequest)(NSURLRequest *_Nullable request, NSError *_Nullable error);

@interface TKAddonInstallJob : NSObject
@property(nonatomic, readonly, copy) NSString *key, *name;
@property(nonatomic, readonly) TKAddonJobState state;
@property(nonatomic, readonly) int64_t received, size;      // bytes; size is 0 when unknown
@property(nonatomic, readonly) double fraction;             // of the whole job, never going back
@property(nonatomic, readonly) BOOL canStop;                // NO while files are moved into place
@property(nonatomic, readonly, nullable) NSError *error;
@property(nonatomic, readonly, copy, nullable) NSDictionary *details; // what a row needs to draw itself
@end

@interface TKAddonInstallQueue : NSObject
@property(class, nonatomic, readonly) TKAddonInstallQueue *shared;
@property(nonatomic, readonly) NSArray<TKAddonInstallJob *> *jobs;  // oldest first, failures included
@property(nonatomic, readonly) NSUInteger activeCount;              // failures not included
@property(nonatomic, readonly) double fraction;                     // of all active jobs
- (instancetype)initWithConfiguration:(NSURLSessionConfiguration *)configuration;
- (nullable TKAddonInstallJob *)jobForKey:(NSString *)key;
// `prepare` finds the archive's request once it is this job's turn; neither a request nor an
// error means that there is nothing to install, which is a success. `install` runs off the main
// queue with the job's progress current, so an extractor can report into it and see a stop.
// `completion` runs once, on the main queue; a stop is NSUserCancelledError. A key already in
// flight is left alone and nil is returned.
- (nullable TKAddonInstallJob *)addKey:(NSString *)key name:(NSString *)name size:(int64_t)size details:(nullable NSDictionary *)details
    prepare:(void (^)(TKAddonJobRequest found))prepare
    install:(BOOL (^)(NSURL *archive, NSError **error))install
    completion:(nullable void (^)(BOOL ok, NSError *_Nullable error))completion;
- (void)stopKey:(NSString *)key;    // also takes a failed job off the list
- (void)stopAll;
- (void)retryKey:(NSString *)key;
@end
NS_ASSUME_NONNULL_END
