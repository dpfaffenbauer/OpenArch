#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Exported from Chrome's framework, which builds with hidden visibility
/// (engine/chromium).
#ifndef OAC_EXPORT
#define OAC_EXPORT __attribute__((visibility("default")))
#endif

/// What a task is, as Chrome's task manager sorts them.
typedef NS_ENUM(NSInteger, OACTaskKind) {
  OACTaskKindOther,
  /// OpenArch's own process: its windows and Chrome's browser side.
  OACTaskKindBrowser,
  OACTaskKindGPU,
  /// Chrome's services: network, audio, storage and the like.
  OACTaskKindUtility,
  /// A web page: a tab, a frame of one in a process of its own, or a page
  /// outside the tabs (DevTools, a popup).
  OACTaskKindPage,
  OACTaskKindExtension,
  /// A dedicated, shared or service worker.
  OACTaskKindWorker,
};

/// One row of Chrome's task manager, as it was at the last refresh. Several
/// tasks can run in one process (the same processID): CPU and memory are
/// the process's then, the same for each of them.
OAC_EXPORT
@interface OACTask : NSObject
/// Chrome's id for the task, the same from refresh to refresh.
@property(readonly) int64_t identifier;
/// The task this one belongs to: a frame's or a worker's page. Its own
/// identifier when it belongs to none.
@property(readonly) int64_t rootIdentifier;
@property(readonly) OACTaskKind kind;
/// Chrome's name for it, in Chrome's language ("Tab: …", "Subframe:
/// https://…", "Extension: …", "GPU Process").
@property(readonly, copy) NSString* title;
@property(readonly) int processID;
/// Percent of one core over the last refresh (above 100 on several
/// cores), or -1 before the first measurement.
@property(readonly) double cpuPercent;
/// The process's memory footprint in bytes, or -1 while not known.
@property(readonly) int64_t memoryBytes;
/// What the task sent and received over the last refresh, bytes per second.
@property(readonly) int64_t networkBytesPerSecond;
/// Whether +[OACTaskManager endTask:] may end it (not OpenArch itself).
@property(readonly) BOOL canEnd;
@end

/// Chrome's task manager: which process runs which tab, frame, extension
/// and worker, and what each takes. Chrome measures only while it runs.
NS_SWIFT_UI_ACTOR
OAC_EXPORT
@interface OACTaskManager : NSObject

/// Starts measuring, once Chromium is ready. |handler| gets every task
/// right away (without CPU and memory) and then once a second, in Chrome's
/// order: OpenArch first, the tasks of one process next to each other.
+ (void)startWithHandler:(void (^)(NSArray<OACTask*>* tasks))handler;
+ (void)stop;
/// Ends the process the task runs in, with every other task in it.
/// Returns NO when there is no such task or it may not be ended.
+ (BOOL)endTask:(int64_t)identifier;

@end

NS_ASSUME_NONNULL_END
