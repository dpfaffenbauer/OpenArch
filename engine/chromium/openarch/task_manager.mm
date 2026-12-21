// OACTaskManager on Chrome's framework: Chrome's own task manager
// (chrome/browser/task_manager), which knows which process runs which tab,
// frame, extension and worker. It measures only while someone observes it;
// OpenArch does while its Task-Manager window is open.

#include "openarch/internal.h"

#include <cmath>
#include <memory>
#include <optional>

#include "base/byte_size.h"
#include "base/functional/bind.h"
#include "base/location.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/process/process_handle.h"
#include "base/task/single_thread_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/task_manager/providers/task.h"
#include "chrome/browser/task_manager/task_manager_interface.h"
#include "chrome/browser/task_manager/task_manager_observer.h"
#include "chrome/browser/task_manager/task_manager_prefs.h"
#include "content/public/browser/web_contents.h"

@interface OACTask ()
@property(readwrite) int64_t identifier;
@property(readwrite) int64_t rootIdentifier;
@property(readwrite) OACTaskKind kind;
@property(readwrite, copy) NSString* title;
@property(readwrite) int processID;
@property(readwrite) double cpuPercent;
@property(readwrite) int64_t memoryBytes;
@property(readwrite) int64_t networkBytesPerSecond;
@property(readwrite) BOOL canEnd;
@end

namespace {

void (^g_handler)(NSArray<OACTask*>*) = nil;

OACTaskKind KindOf(task_manager::Task::Type type) {
  switch (type) {
    case task_manager::Task::BROWSER:
      return OACTaskKindBrowser;
    case task_manager::Task::GPU:
      return OACTaskKindGPU;
    case task_manager::Task::UTILITY:
      return OACTaskKindUtility;
    case task_manager::Task::RENDERER:
    case task_manager::Task::GUEST:
      return OACTaskKindPage;
    case task_manager::Task::EXTENSION:
      return OACTaskKindExtension;
    case task_manager::Task::DEDICATED_WORKER:
    case task_manager::Task::SHARED_WORKER:
    case task_manager::Task::SERVICE_WORKER:
      return OACTaskKindWorker;
    default:
      return OACTaskKindOther;
  }
}

// Whether the task's process may be ended: Chrome's policy allows it, the
// process has started, and it is not OpenArch's own.
bool MayEnd(task_manager::TaskManagerInterface* manager, task_manager::TaskId task_id) {
  return task_manager::IsEndProcessEnabled() &&
         manager->GetProcessId(task_id) != base::GetCurrentProcId() &&
         manager->IsTaskKillable(task_id);
}

// Observes Chrome's task manager, which refreshes once a second for it,
// and hands each refresh to OACTaskManager's handler.
class TaskWatcher : public task_manager::TaskManagerObserver {
 public:
  TaskWatcher()
      : task_manager::TaskManagerObserver(
            base::Seconds(1),
            task_manager::REFRESH_TYPE_CPU |
                task_manager::REFRESH_TYPE_MEMORY_FOOTPRINT |
                task_manager::REFRESH_TYPE_NETWORK_USAGE) {
    task_manager::TaskManagerInterface::GetTaskManager()->AddObserver(this);
  }

  ~TaskWatcher() override {
    if (observed_task_manager()) {
      observed_task_manager()->RemoveObserver(this);
    }
  }

  void OnTasksRefreshed(const task_manager::TaskIdList& ids) override {
    Report(ids);
  }

  // The tasks as they are now, before the first refresh.
  void ReportNow() {
    if (observed_task_manager()) {
      Report(observed_task_manager()->GetTaskIdsList());
    }
  }

  base::WeakPtr<TaskWatcher> AsWeakPtr() { return weak_factory_.GetWeakPtr(); }

 private:
  void Report(const task_manager::TaskIdList& ids) {
    task_manager::TaskManagerInterface* manager = observed_task_manager();
    void (^handler)(NSArray<OACTask*>*) = g_handler;
    if (!manager || !handler) {
      return;
    }
    NSMutableArray<OACTask*>* tasks = [NSMutableArray arrayWithCapacity:ids.size()];
    for (task_manager::TaskId task_id : ids) {
      OACTask* task = [[OACTask alloc] init];
      task.identifier = task_id;
      task.rootIdentifier = manager->GetRootTaskId(task_id);
      task.kind = KindOf(manager->GetType(task_id));
      task.title = openarch::ToNSString(manager->GetTitle(task_id));
      task.processID = static_cast<int>(manager->GetProcessId(task_id));
      const double cpu = manager->GetPlatformIndependentCPUUsage(task_id);
      task.cpuPercent = std::isfinite(cpu) ? cpu : -1;
      const std::optional<base::ByteSize> memory = manager->GetMemoryFootprintUsage(task_id);
      task.memoryBytes = memory ? static_cast<int64_t>(memory->InBytes()) : -1;
      task.networkBytesPerSecond =
          static_cast<int64_t>(manager->GetNetworkUsage(task_id).InBytes());
      task.canEnd = MayEnd(manager, task_id);
      [tasks addObject:task];
    }
    // The handler may stop the task manager, which deletes this watcher.
    handler(tasks);
  }

  base::WeakPtrFactory<TaskWatcher> weak_factory_{this};
};

std::unique_ptr<TaskWatcher>& Watcher() {
  static base::NoDestructor<std::unique_ptr<TaskWatcher>> watcher;
  return *watcher;
}

}  // namespace

namespace openarch {

int64_t TaskIdForContents(content::WebContents* contents) {
  if (!contents || !Watcher()) {
    return -1;
  }
  return task_manager::TaskManagerInterface::GetTaskManager()->GetTaskIdForWebContents(contents);
}

void StopTaskManager() {
  Watcher().reset();
  g_handler = nil;
}

}  // namespace openarch

@implementation OACTask
@end

@implementation OACTaskManager

+ (void)startWithHandler:(void (^)(NSArray<OACTask*>*))handler {
  g_handler = [handler copy];
  if (Watcher() || !openarch::IsReady()) {
    return;
  }
  Watcher() = std::make_unique<TaskWatcher>();
  // Not from inside this call: the caller is still setting itself up.
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&TaskWatcher::ReportNow, Watcher()->AsWeakPtr()));
}

+ (void)stop {
  openarch::StopTaskManager();
}

+ (BOOL)endTask:(int64_t)identifier {
  if (!Watcher()) {
    return NO;
  }
  task_manager::TaskManagerInterface* manager =
      task_manager::TaskManagerInterface::GetTaskManager();
  if (!manager->IsTaskValid(identifier) || !MayEnd(manager, identifier)) {
    return NO;
  }
  return manager->KillTask(identifier);
}

@end
