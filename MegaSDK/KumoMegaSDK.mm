#import "KumoMegaSDK.h"

// MEGA's header warns under Kumo's flags (mostly doc comments). Those are
// MEGA's to fix, so they never fail Kumo's build.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include "megaapi.h"
#pragma clang diagnostic pop

#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <unordered_map>

/// Adapts Kumo's renderer to the SDK's `MegaGfxProcessor`. The SDK keeps a raw
/// pointer to it and calls it from one graphics thread, between `readBitmap`
/// and `freeBitmap`. The client owns it and destroys it after its `MegaApi` has
/// joined that thread.
class KumoGfxProcessor : public mega::MegaGfxProcessor {
 public:
  explicit KumoGfxProcessor(id<KumoMegaGfxRenderer> renderer)
      : renderer_(renderer),
        imageFormats_([renderer imageFormats].UTF8String),
        videoFormats_([renderer videoFormats].UTF8String) {}

  ~KumoGfxProcessor() override { freeBitmap(); }

  bool readBitmap(const char *name, const char *path) override {
    @autoreleasepool {
      return [renderer_ readFileNamed:@(name) atPath:@(path)];
    }
  }

  int getWidth() override { return static_cast<int>([renderer_ imageWidth]); }

  int getHeight() override { return static_cast<int>([renderer_ imageHeight]); }

  int getBitmapDataSize(int width, int height, int px, int py, int rw, int rh, int hint) override {
    @autoreleasepool {
      data_ =
          [renderer_ imageDataForWidth:width
                                height:height
                                    px:px
                                    py:py
                                    rw:rw
                                    rh:rh
                             allowsPNG:(hint & mega::MegaGfxProcessor::GFX_HINT_FORMAT_PNG) != 0];
      return data_ ? static_cast<int>(data_.length) : 0;
    }
  }

  bool getBitmapData(char *bitmapData, size_t size) override {
    if (!data_ || size != data_.length) {
      return false;
    }
    std::memcpy(bitmapData, data_.bytes, size);
    return true;
  }

  void freeBitmap() override {
    @autoreleasepool {
      [renderer_ freeImage];
      data_ = nil;
    }
  }

  const char *supportedImageFormats() override { return imageFormats_.c_str(); }

  const char *supportedVideoFormats() override { return videoFormats_.c_str(); }

 private:
  id<KumoMegaGfxRenderer> renderer_;
  std::string imageFormats_;
  std::string videoFormats_;
  NSData *__strong data_;
};

struct KumoMegaClientState {
  std::string accountLabel;
  /// One cancel token per download run in this client, keyed by run
  /// identifier. The mutex guards the map and the token pointers, because the
  /// caller starts and cancels while the SDK thread finishes.
  std::mutex downloadsMutex;
  std::map<std::string, std::shared_ptr<mega::MegaCancelToken>> downloads;
  /// One cancel token per upload run in this client, keyed by the token the
  /// caller chose. A newer save cancels the older run through this map.
  std::mutex uploadsMutex;
  std::map<uint64_t, std::shared_ptr<mega::MegaCancelToken>> uploads;
  /// The SDK transfer tag of each streamed read, keyed by the caller's run
  /// identifier. `startStreaming` has no cancel token, so a cancel finds the
  /// read by its tag once the SDK thread started it.
  std::mutex streamsMutex;
  std::map<std::string, int> streamTags;
  // A cancel can arrive before the SDK reports the transfer's tag; it is
  // applied as soon as the start block registers one.
  std::set<std::string> cancelledStreams;
  /// The listener that reports downloads the SDK resumed after a restart.
  /// It must die after the MegaApi joins its worker thread, so `api` is
  /// declared last.
  std::unique_ptr<mega::MegaListener> resumedDownloads;
  /// The listener that reports uploads the SDK resumed after a restart.
  std::unique_ptr<mega::MegaListener> resumedUploads;
  /// Paths with an upload the SDK is running outside a call in this process.
  std::set<std::string> activeUploadPaths;
  std::map<std::string, int> activeUploadTags;
  void (^resumedUploadStart)(NSString *, NSString *, uint64_t, long long, long long);
  void (^resumedUploadProgress)(NSString *, long long, long long);
  void (^resumedUploadFinish)(NSString *, uint64_t, long long, BOOL, KumoMegaFailure *);
  /// The listener that reports node changes. `addListener` keeps it on the SDK
  /// thread, so the app's store transaction finishes before MEGA commits.
  std::unique_ptr<mega::MegaListener> nodeChanges;
  std::mutex changeMutex;
  KumoMegaNodeEventHandler nodeChangeHandler;
  /// Downloads the SDK runs without a per-call listener in this process,
  /// keyed by node. Guarded by `activeMutex`.
  std::mutex activeMutex;
  std::map<uint64_t, int> activeDownloadTags;
  void (^activeProgress)(uint64_t, long long, long long);
  void (^activeFinish)(NSString *, uint64_t, long long, BOOL, KumoMegaFailure *);
  /// The app's `EVENT_STORAGE` callback. Guarded by `activeMutex`.
  void (^storageStateHandler)(KumoMegaStorageState);
  /// Every transfer this client starts carries this in its app data, so the
  /// global listener can tell its own downloads from a resumed one.
  NSString *__strong runID;
  /// The SDK's graphics processor. It must outlive `api`, which owns the
  /// graphics thread that calls it, so it is declared before it.
  std::unique_ptr<KumoGfxProcessor> gfx;
  /// Copies of `api` and shutdown's reset both take this mutex, so a caller
  /// never reads a shared_ptr another thread is replacing.
  mutable std::mutex apiMutex;
  std::shared_ptr<mega::MegaApi> api;
};

/// The API pointer a public call uses. Holding the copy keeps the client alive
/// until the call returns; `shutdown` can then reset the state's owner safely.
std::shared_ptr<mega::MegaApi> KumoApi(KumoMegaClientState *state) {
  std::lock_guard<std::mutex> lock(state->apiMutex);
  return state->api;
}

@interface KumoMegaClient () {
  std::unique_ptr<KumoMegaClientState> _state;
}
@end

@interface KumoMegaNode ()
@property (nonatomic, readwrite) uint64_t handle;
@property (nonatomic, readwrite) uint64_t parentHandle;
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, readwrite) KumoMegaNodeKind kind;
@property (nonatomic, readwrite) long long size;
@property (nonatomic, copy, readwrite) NSDate *creationDate;
@property (nonatomic, copy, readwrite) NSDate *modificationDate;
@property (nonatomic, copy, readwrite, nullable) NSString *fingerprint;
@property (nonatomic, readwrite) BOOL removed;
- (instancetype)initWithHandle:(uint64_t)handle
                  parentHandle:(uint64_t)parentHandle
                          name:(NSString *)name
                          kind:(KumoMegaNodeKind)kind
                          size:(long long)size
                  creationDate:(NSDate *)creationDate
              modificationDate:(NSDate *)modificationDate
                   fingerprint:(nullable NSString *)fingerprint
                       removed:(BOOL)removed;
@end

@interface KumoMegaAccount ()
@property (nonatomic, readwrite) uint64_t userHandle;
@property (nonatomic, copy, readwrite) NSString *email;
- (instancetype)initWithUserHandle:(uint64_t)userHandle email:(NSString *)email;
@end

@interface KumoMegaAccountDetails ()
@property (nonatomic, readwrite) long long storageUsed;
@property (nonatomic, readwrite) long long storageTotal;
- (instancetype)initWithStorageUsed:(long long)storageUsed storageTotal:(long long)storageTotal;
@end

@interface KumoMegaFetchProgress ()
@property (nonatomic, readwrite) long long loaded;
@property (nonatomic, readwrite) long long total;
- (instancetype)initWithLoaded:(long long)loaded total:(long long)total;
@end

@interface KumoMegaTransferProgress ()
@property (nonatomic, readwrite) long long transferred;
@property (nonatomic, readwrite) long long total;
- (instancetype)initWithTransferred:(long long)transferred total:(long long)total;
@end

@interface KumoMegaSession ()
@property (nonatomic, copy, readwrite) NSString *userAgent;
@property (nonatomic, copy, readwrite) NSDate *creationDate;
@property (nonatomic, readwrite) BOOL current;
@property (nonatomic, readwrite) BOOL alive;
- (instancetype)initWithUserAgent:(NSString *)userAgent
                     creationDate:(NSDate *)creationDate
                          current:(BOOL)current
                            alive:(BOOL)alive;
@end

@interface KumoMegaFailure ()
@property (nonatomic, readwrite) NSInteger code;
@property (nonatomic, copy, readwrite) NSString *message;
- (instancetype)initWithCode:(NSInteger)code message:(NSString *)message;
@end

@implementation KumoMegaNode
- (instancetype)initWithHandle:(uint64_t)handle
                  parentHandle:(uint64_t)parentHandle
                          name:(NSString *)name
                          kind:(KumoMegaNodeKind)kind
                          size:(long long)size
                  creationDate:(NSDate *)creationDate
              modificationDate:(NSDate *)modificationDate
                   fingerprint:(nullable NSString *)fingerprint
                       removed:(BOOL)removed {
  self = [super init];
  if (self) {
    _handle = handle;
    _parentHandle = parentHandle;
    _name = [name copy];
    _kind = kind;
    _size = size;
    _creationDate = [creationDate copy];
    _modificationDate = [modificationDate copy];
    _fingerprint = [fingerprint copy];
    _removed = removed;
  }
  return self;
}
@end

@implementation KumoMegaAccount
- (instancetype)initWithUserHandle:(uint64_t)userHandle email:(NSString *)email {
  self = [super init];
  if (self) {
    _userHandle = userHandle;
    _email = [email copy];
  }
  return self;
}
@end

@implementation KumoMegaAccountDetails
- (instancetype)initWithStorageUsed:(long long)storageUsed storageTotal:(long long)storageTotal {
  self = [super init];
  if (self) {
    _storageUsed = storageUsed;
    _storageTotal = storageTotal;
  }
  return self;
}
@end

@implementation KumoMegaFetchProgress
- (instancetype)initWithLoaded:(long long)loaded total:(long long)total {
  self = [super init];
  if (self) {
    _loaded = loaded;
    _total = total;
  }
  return self;
}
@end

@implementation KumoMegaTransferProgress
- (instancetype)initWithTransferred:(long long)transferred total:(long long)total {
  self = [super init];
  if (self) {
    _transferred = transferred;
    _total = total;
  }
  return self;
}
@end

@implementation KumoMegaSession
- (instancetype)initWithUserAgent:(NSString *)userAgent
                     creationDate:(NSDate *)creationDate
                          current:(BOOL)current
                            alive:(BOOL)alive {
  self = [super init];
  if (self) {
    _userAgent = [userAgent copy];
    _creationDate = [creationDate copy];
    _current = current;
    _alive = alive;
  }
  return self;
}
@end

@implementation KumoMegaFailure
- (instancetype)initWithCode:(NSInteger)code message:(NSString *)message {
  self = [super init];
  if (self) {
    _code = code;
    _message = [message copy];
  }
  return self;
}

- (NSString *)description {
  return [NSString stringWithFormat:@"MEGA failure %ld: %@", (long)_code, _message];
}
@end

namespace {

std::mutex g_threadLabelsMutex;
std::unordered_map<std::thread::id, std::string> g_threadLabels;

/// Remembers that lines logged on the current thread belong to `label`. The
/// SDK calls `onRequestStart` on the client's worker thread.
void KumoRegisterLogThread(const std::string &label) {
  if (label.empty()) {
    return;
  }
  std::lock_guard<std::mutex> lock(g_threadLabelsMutex);
  g_threadLabels[std::this_thread::get_id()] = label;
}

std::string KumoLogLabelForCurrentThread() {
  std::lock_guard<std::mutex> lock(g_threadLabelsMutex);
  auto it = g_threadLabels.find(std::this_thread::get_id());
  return it == g_threadLabels.end() ? std::string() : it->second;
}

/// Erases every thread a departed client owned. It runs after the MegaApi has
/// joined its worker thread, so a reused thread ID cannot inherit the old
/// Account's label.
void KumoUnregisterLogThreads(const std::string &label) {
  if (label.empty()) {
    return;
  }
  std::lock_guard<std::mutex> lock(g_threadLabelsMutex);
  for (auto it = g_threadLabels.begin(); it != g_threadLabels.end();) {
    if (it->second == label) {
      it = g_threadLabels.erase(it);
    } else {
      ++it;
    }
  }
}

/// A request listener that copies the SDK's values into Objective-C objects
/// before it deletes itself. The SDK calls these on its own thread.
class KumoRequestListener : public mega::MegaRequestListener {
 public:
  using Finish = void (^)(mega::MegaRequest *request, mega::MegaError *error);
  using Update = void (^)(mega::MegaRequest *request);

  KumoRequestListener(Finish finish, Update update = nil, std::string accountLabel = "")
      : finish_([finish copy]), update_([update copy]), accountLabel_(std::move(accountLabel)) {}

  void onRequestStart(mega::MegaApi *, mega::MegaRequest *) override {
    KumoRegisterLogThread(accountLabel_);
  }

  void onRequestFinish(mega::MegaApi *, mega::MegaRequest *request,
                       mega::MegaError *error) override {
    KumoRegisterLogThread(accountLabel_);
    Finish finish = finish_;
    finish_ = nil;
    update_ = nil;
    if (finish) {
      @autoreleasepool {
        finish(request, error);
      }
    }
    delete this;
  }

  void onRequestUpdate(mega::MegaApi *, mega::MegaRequest *request) override {
    KumoRegisterLogThread(accountLabel_);
    Update update = update_;
    if (update) {
      @autoreleasepool {
        update(request);
      }
    }
  }

 private:
  Finish finish_;
  Update update_;
  std::string accountLabel_;
};

/// Copies a transfer's progress and finish into blocks, then deletes itself.
class KumoTransferListener : public mega::MegaTransferListener {
 public:
  using Start = void (^)(int tag);
  using Progress = void (^)(long long transferred, long long total);
  using Finish = void (^)(mega::MegaTransfer *transfer, mega::MegaError *error);

  KumoTransferListener(Start start, Progress progress, Finish finish)
      : start_([start copy]), progress_([progress copy]), finish_([finish copy]) {}

  void onTransferStart(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    Start start = start_;
    if (start) {
      @autoreleasepool {
        start(transfer->getTag());
      }
    }
  }

  void onTransferUpdate(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    Progress progress = progress_;
    if (!progress) {
      return;
    }
    @autoreleasepool {
      progress(transfer->getTransferredBytes(), transfer->getTotalBytes());
    }
  }

  void onTransferFinish(mega::MegaApi *, mega::MegaTransfer *transfer,
                        mega::MegaError *error) override {
    Finish finish = finish_;
    start_ = nil;
    progress_ = nil;
    finish_ = nil;
    if (finish) {
      @autoreleasepool {
        finish(transfer, error);
      }
    }
    delete this;
  }

 private:
  Start start_;
  Progress progress_;
  Finish finish_;
};

/// Delivers one streamed read's buffers. The SDK calls `onTransferData` on its
/// thread and waits, so the block must not block; the position starts at the
/// read's offset and follows the buffers in file order
/// (`docs/research/mega-streaming.md`).
class KumoStreamListener : public mega::MegaTransferListener {
 public:
  using Start = void (^)(int tag);
  using Data = BOOL (^)(long long offset, NSData *data);
  using Finish = void (^)(mega::MegaTransfer *transfer, mega::MegaError *error);

  KumoStreamListener(long long position, Start start, Data data, Finish finish)
      : position_(position), start_([start copy]), data_([data copy]), finish_([finish copy]) {}

  void onTransferStart(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    Start start = start_;
    if (start) {
      @autoreleasepool {
        start(transfer->getTag());
      }
    }
  }

  bool onTransferData(mega::MegaApi *, mega::MegaTransfer *, char *buffer, size_t size) override {
    Data data = data_;
    if (!data) {
      return false;
    }
    const long long offset = position_;
    position_ += static_cast<long long>(size);
    @autoreleasepool {
      return data(offset, [NSData dataWithBytes:buffer length:size]);
    }
  }

  void onTransferFinish(mega::MegaApi *, mega::MegaTransfer *transfer,
                        mega::MegaError *error) override {
    Finish finish = finish_;
    start_ = nil;
    data_ = nil;
    finish_ = nil;
    if (finish) {
      @autoreleasepool {
        finish(transfer, error);
      }
    }
    delete this;
  }

 private:
  long long position_;
  Start start_;
  Data data_;
  Finish finish_;
};

KumoMegaFailure *KumoFailureFromError(mega::MegaError *error);
KumoMegaNode *KumoNode(mega::MegaNode *node);
KumoMegaStorageState KumoStorageState(int value);

/// Reports node changes on the SDK thread. `MegaApi::addListener` keeps this
/// listener on the caller's thread, so the block's store transaction finishes
/// before `notifypurge` commits the new sequence number (ADR-0004).
class KumoNodeChangeListener : public mega::MegaListener {
 public:
  explicit KumoNodeChangeListener(KumoMegaClientState *state) : state_(state) {}

  void onEvent(mega::MegaApi *, mega::MegaEvent *event) override {
    if (!event || event->getType() != mega::MegaEvent::EVENT_RELOADING) {
      return;
    }
    auto handler = KumoHandler();
    if (!handler) {
      return;
    }
    @autoreleasepool {
      handler(KumoMegaNodeEventKindReloading, nil);
    }
  }

  void onNodesUpdate(mega::MegaApi *, mega::MegaNodeList *nodes) override {
    auto handler = KumoHandler();
    if (!handler) {
      return;
    }
    if (!nodes) {
      // The NULL list ends every full fetch: a routine resume and a reload.
      @autoreleasepool {
        handler(KumoMegaNodeEventKindBatchEnded, nil);
      }
      return;
    }
    @autoreleasepool {
      NSMutableArray<KumoMegaNode *> *changes =
          [NSMutableArray arrayWithCapacity:(NSUInteger)nodes->size()];
      for (int index = 0; index < nodes->size(); index++) {
        KumoMegaNode *node = KumoNode(nodes->get(index));
        if (node) {
          [changes addObject:node];
        }
      }
      handler(KumoMegaNodeEventKindChanges, changes);
    }
  }

 private:
  KumoMegaNodeEventHandler KumoHandler() {
    std::lock_guard<std::mutex> lock(state_->changeMutex);
    return state_->nodeChangeHandler;
  }

  KumoMegaClientState *state_;
};

/// Downloads the SDK runs on its own: resumed from its transfer cache after a
/// restart, or one a new call joins. They have no per-transfer listener, so a
/// global one reports their progress and finish (ADR-0013).
class KumoResumedDownloadListener : public mega::MegaListener {
 public:
  explicit KumoResumedDownloadListener(KumoMegaClientState *state) : state_(state) {}

  void onTransferStart(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    if (!KumoIsOurs(transfer)) {
      return;
    }
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    state_->activeDownloadTags[transfer->getNodeHandle()] = transfer->getTag();
  }

  void onTransferUpdate(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    if (!KumoIsOurs(transfer)) {
      return;
    }
    auto progress = KumoActiveProgress();
    if (!progress) {
      return;
    }
    @autoreleasepool {
      progress(transfer->getNodeHandle(), transfer->getTransferredBytes(),
               transfer->getTotalBytes());
    }
  }

  void onTransferFinish(mega::MegaApi *, mega::MegaTransfer *transfer,
                        mega::MegaError *error) override {
    if (!KumoIsOurs(transfer)) {
      return;
    }
    {
      std::lock_guard<std::mutex> lock(state_->activeMutex);
      state_->activeDownloadTags.erase(transfer->getNodeHandle());
    }
    auto finish = KumoActiveFinish();
    if (!finish) {
      return;
    }
    const char *path = transfer->getPath();
    NSString *localPath = path ? @(path) : @"";
    BOOL cancelled = transfer->getState() == mega::MegaTransfer::STATE_CANCELLED;
    KumoMegaFailure *failure = KumoFailureFromError(error);
    @autoreleasepool {
      finish(localPath, transfer->getNodeHandle(), transfer->getTotalBytes(), cancelled, failure);
    }
  }

 private:
  bool KumoIsOurs(mega::MegaTransfer *transfer) {
    if (transfer->getType() != mega::MegaTransfer::TYPE_DOWNLOAD) {
      return false;
    }
    const char *appData = transfer->getAppData();
    return !(appData && state_->runID && [@(appData) isEqualToString:state_->runID]);
  }

  void (^KumoActiveProgress())(uint64_t, long long, long long) {
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    return state_->activeProgress;
  }

  void (^KumoActiveFinish())(NSString *, uint64_t, long long, BOOL, KumoMegaFailure *) {
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    return state_->activeFinish;
  }

  void (^KumoStorageHandler())(KumoMegaStorageState) {
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    return state_->storageStateHandler;
  }

  void onEvent(mega::MegaApi *, mega::MegaEvent *event) override {
    if (!event || event->getType() != mega::MegaEvent::EVENT_STORAGE) {
      return;
    }
    auto handler = KumoStorageHandler();
    if (!handler) {
      return;
    }
    int value = static_cast<int>(event->getNumber());
    if (value < mega::MegaApi::STORAGE_STATE_GREEN ||
        value > mega::MegaApi::STORAGE_STATE_PAYWALL ||
        value == mega::MegaApi::STORAGE_STATE_CHANGE) {
      return;
    }
    @autoreleasepool {
      handler(KumoStorageState(value));
    }
  }

  KumoMegaClientState *state_;
};

/// Uploads the SDK runs on its own: resumed from its transfer cache after a
/// restart. They have no per-transfer listener, so a global one reports their
/// start with the bytes already sent, progress and finish (ADR-0012).
class KumoResumedUploadListener : public mega::MegaListener {
 public:
  explicit KumoResumedUploadListener(KumoMegaClientState *state) : state_(state) {}

  void onTransferStart(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    if (!KumoIsOurs(transfer)) {
      return;
    }
    const char *path = transfer->getPath();
    if (!path) {
      return;
    }
    NSString *localPath = @(path);
    NSString *name = transfer->getFileName() ? @(transfer->getFileName()) : @"";
    {
      std::lock_guard<std::mutex> lock(state_->activeMutex);
      state_->activeUploadPaths.insert(path);
      state_->activeUploadTags[path] = transfer->getTag();
    }
    auto start = KumoStart();
    if (!start) {
      return;
    }
    @autoreleasepool {
      start(localPath, name, transfer->getParentHandle(), transfer->getTransferredBytes(),
            transfer->getTotalBytes());
    }
  }

  void onTransferUpdate(mega::MegaApi *, mega::MegaTransfer *transfer) override {
    if (!KumoIsOurs(transfer)) {
      return;
    }
    const char *path = transfer->getPath();
    if (!path) {
      return;
    }
    auto progress = KumoProgress();
    if (!progress) {
      return;
    }
    @autoreleasepool {
      progress(@(path), transfer->getTransferredBytes(), transfer->getTotalBytes());
    }
  }

  void onTransferFinish(mega::MegaApi *, mega::MegaTransfer *transfer,
                        mega::MegaError *error) override {
    if (!KumoIsOurs(transfer)) {
      return;
    }
    const char *path = transfer->getPath();
    if (!path) {
      return;
    }
    std::string key = path;
    {
      std::lock_guard<std::mutex> lock(state_->activeMutex);
      state_->activeUploadPaths.erase(key);
      state_->activeUploadTags.erase(key);
    }
    auto finish = KumoFinish();
    if (!finish) {
      return;
    }
    BOOL cancelled = transfer->getState() == mega::MegaTransfer::STATE_CANCELLED;
    KumoMegaFailure *failure = KumoFailureFromError(error);
    @autoreleasepool {
      finish(@(path), transfer->getNodeHandle(), transfer->getTotalBytes(), cancelled, failure);
    }
  }

 private:
  bool KumoIsOurs(mega::MegaTransfer *transfer) {
    if (transfer->getType() != mega::MegaTransfer::TYPE_UPLOAD) {
      return false;
    }
    const char *appData = transfer->getAppData();
    return !(appData && state_->runID && [@(appData) isEqualToString:state_->runID]);
  }

  void (^KumoStart())(NSString *, NSString *, uint64_t, long long, long long) {
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    return state_->resumedUploadStart;
  }

  void (^KumoProgress())(NSString *, long long, long long) {
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    return state_->resumedUploadProgress;
  }

  void (^KumoFinish())(NSString *, uint64_t, long long, BOOL, KumoMegaFailure *) {
    std::lock_guard<std::mutex> lock(state_->activeMutex);
    return state_->resumedUploadFinish;
  }

  KumoMegaClientState *state_;
};

void KumoConfigureSDKLogging() {
  static std::once_flag once;
  std::call_once(once, [] {
    mega::MegaApi::setLogLevel(mega::MegaApi::LOG_LEVEL_INFO);
    mega::MegaApi::setLogJSON(0);
    mega::MegaApi::setLogToConsole(false);
  });
}

mega::MegaLogger *g_logger = nullptr;
std::mutex g_loggerMutex;

class KumoMegaLogger : public mega::MegaLogger {
 public:
  explicit KumoMegaLogger(KumoMegaLogHandler handler) : handler_([handler copy]) {}

  void log(const char *time, int level, const char *source, const char *message) override {
    KumoMegaLogHandler handler = handler_;
    if (!handler) {
      return;
    }
    @autoreleasepool {
      std::string label = KumoLogLabelForCurrentThread();
      handler(time ? @(time) : @"", (NSInteger)level, source ? @(source) : @"",
              message ? @(message) : @"", label.empty() ? nil : @(label.c_str()));
    }
  }

 private:
  KumoMegaLogHandler handler_;
};

KumoMegaFailure *KumoFailure(NSInteger code, NSString *message) {
  return [[KumoMegaFailure alloc] initWithCode:code message:message];
}

KumoMegaFailure *KumoFailureFromError(mega::MegaError *error) {
  if (!error) {
    return nil;
  }
  NSInteger code = error->getErrorCode();
  if (code == 0) {
    return nil;
  }
  const char *text = error->getErrorString();
  return KumoFailure(code, text ? @(text) : @"");
}

KumoMegaStorageState KumoStorageState(int value) {
  switch (value) {
    case mega::MegaApi::STORAGE_STATE_ORANGE:
      return KumoMegaStorageStateOrange;
    case mega::MegaApi::STORAGE_STATE_RED:
      return KumoMegaStorageStateRed;
    case mega::MegaApi::STORAGE_STATE_PAYWALL:
      return KumoMegaStorageStatePaywall;
    default:
      return KumoMegaStorageStateGreen;
  }
}

/// The failure for an Account read that only needs a Session, as
/// `getAccountDetails` and `getUserAttribute` do.
KumoMegaFailure *KumoShutdownFailure() {
  return KumoFailure(KumoMegaClientCodeNotSignedIn, @"Kumo has shut down");
}

KumoMegaFailure *KumoSignedInFailure(mega::MegaApi *api) {
  if (!api) {
    return KumoShutdownFailure();
  }
  mega::MegaHandle user = api->getMyUserHandleBinary();
  if (user == 0 || user == mega::INVALID_HANDLE) {
    return KumoFailure(KumoMegaClientCodeNotSignedIn, @"Not signed in");
  }
  return nil;
}

/// The failure for a node or Account read, or nil when the tree is available.
/// MEGA's getters return NULL before a fetch; the signed-out case is separate.
KumoMegaFailure *KumoReadFailure(mega::MegaApi *api) {
  if (!api) {
    return KumoShutdownFailure();
  }
  // isLoggedIn() is updated after the login request finishes, so read the
  // engine's user handle, which CommandLogin sets before the request callback.
  mega::MegaHandle user = api->getMyUserHandleBinary();
  if (user == 0 || user == mega::INVALID_HANDLE) {
    return KumoFailure(KumoMegaClientCodeNotSignedIn, @"Not signed in");
  }
  if (!api->isFilesystemAvailable()) {
    return KumoFailure(KumoMegaClientCodeNodesNotFetched, @"Nodes are not fetched");
  }
  return nil;
}

KumoMegaNode *KumoNode(mega::MegaNode *node) {
  if (!node) {
    return nil;
  }
  const char *name = node->getName();
  const char *fingerprint = node->getFingerprint();
  return [[KumoMegaNode alloc]
        initWithHandle:node->getHandle()
          parentHandle:node->getParentHandle()
                  name:name ? @(name) : @""
                  kind:node->isFolder() ? KumoMegaNodeKindFolder : KumoMegaNodeKindFile
                  size:node->getSize()
          creationDate:[NSDate
                           dateWithTimeIntervalSince1970:(NSTimeInterval)node->getCreationTime()]
      modificationDate:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)
                                                                 node->getModificationTime()]
           fingerprint:fingerprint ? @(fingerprint) : nil
               removed:node->isRemoved()];
}

KumoMegaAccount *KumoAccount(mega::MegaApi *api) {
  char *email = api->getMyEmail();
  mega::MegaHandle handle = api->getMyUserHandleBinary();
  if (!email || handle == mega::INVALID_HANDLE) {
    delete[] email;
    return nil;
  }
  NSString *text = @(email);
  delete[] email;
  return [[KumoMegaAccount alloc] initWithUserHandle:handle email:text];
}

NSString *KumoUserAgent() {
  NSBundle *bundle = [NSBundle bundleForClass:KumoMegaClient.class];
  NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
  if (version.length == 0) {
    version = @"0";
  }
  NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
  return [NSString stringWithFormat:@"Kumo/%@ (macOS %ld.%ld)", version, (long)os.majorVersion,
                                    (long)os.minorVersion];
}

}  // namespace

@implementation KumoMegaClient

+ (NSString *)userAgent {
  return KumoUserAgent();
}

- (NSString *)clientUserAgent {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return @"";
  }
  const char *userAgent = api->getUserAgent();
  return userAgent ? @(userAgent) : @"";
}

- (instancetype)initWithBasePath:(NSString *)basePath {
  return [self initWithBasePath:basePath accountLabel:nil gfx:nil];
}

- (instancetype)initWithBasePath:(NSString *)basePath accountLabel:(NSString *)accountLabel {
  return [self initWithBasePath:basePath accountLabel:accountLabel gfx:nil];
}

- (instancetype)initWithBasePath:(NSString *)basePath
                    accountLabel:(NSString *)accountLabel
                             gfx:(id<KumoMegaGfxRenderer>)gfx {
  self = [super init];
  if (self) {
    KumoConfigureSDKLogging();
    _state = std::make_unique<KumoMegaClientState>();
    _state->accountLabel = accountLabel ? accountLabel.UTF8String : "";
    _state->runID = [[NSUUID UUID] UUIDString];
    const char *userAgent = [KumoMegaClient userAgent].UTF8String;
    if (gfx) {
      _state->gfx = std::make_unique<KumoGfxProcessor>(gfx);
      mega::MegaGfxProvider *provider =
          mega::MegaGfxProvider::createExternalInstance(_state->gfx.get());
      _state->api = std::make_unique<mega::MegaApi>("", provider, basePath.UTF8String, userAgent);
      // The SDK took the provider's implementation. The wrapper is the caller's
      // to free once the constructor returns (`include/megaapi.h:12450-12464`).
      delete provider;
    } else {
      _state->api = std::make_unique<mega::MegaApi>("", basePath.UTF8String, userAgent);
    }
    // The SDK's cURL logging carries the raw session ID; keep it off for good.
    _state->api->setLogExtraForModules(false, false);
    if (!_state->accountLabel.empty()) {
      _state->api->setLoggingName(_state->accountLabel.c_str());
    }
  }
  return self;
}

- (void)dealloc {
  // ~MegaApiImpl joins the SDK thread (src/megaapi_impl.cpp:7399-7406). A
  // request completion can release this client on that thread, where joining it
  // would deadlock, so the MegaApi is destroyed on a global queue instead.
  KumoMegaClientState *state = _state.release();
  if (!state) {
    return;
  }
  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
    // `delete state` destroys the MegaApi, which joins the client's worker
    // thread. Only then can the label be dropped without a reused thread ID
    // inheriting it.
    std::string label = state->accountLabel;
    delete state;
    KumoUnregisterLogThreads(label);
  });
}

- (void)signInWithEmail:(NSString *)email
               password:(NSString *)password
                   code:(NSString *)code
             completion:(void (^)(NSString *_Nullable, KumoMegaAccount *_Nullable,
                                  KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(nil, nil, KumoShutdownFailure());
    return;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, nil, failure);
          return;
        }
        char *dumped = listenerApi->dumpSession();
        NSString *session = nil;
        if (dumped) {
          session = @(dumped);
          delete[] dumped;
        }
        KumoMegaAccount *account = KumoAccount(listenerApi);
        if (!account && session) {
          account = [[KumoMegaAccount alloc] initWithUserHandle:listenerApi->getMyUserHandleBinary()
                                                          email:email];
        }
        if (!session) {
          completion(
              nil, nil,
              KumoFailure(KumoMegaClientCodeMissingSessionKey, @"MEGA returned no Session string"));
          return;
        }
        if (!account || account.userHandle == mega::INVALID_HANDLE || account.userHandle == 0) {
          completion(nil, nil,
                     KumoFailure(KumoMegaClientCodeMissingUserHandle,
                                 @"MEGA returned no user handle for the Session"));
          return;
        }
        if (account.email.length == 0) {
          completion(nil, nil,
                     KumoFailure(KumoMegaClientCodeMissingAccountEmail,
                                 @"MEGA returned no email for the Account"));
          return;
        }
        completion(session, account, nil);
      },
      nil, _state->accountLabel);
  if (code.length > 0) {
    api->multiFactorAuthLogin(email.UTF8String, password.UTF8String, code.UTF8String, listener);
  } else {
    api->login(email.UTF8String, password.UTF8String, listener);
  }
}

- (void)resumeWithSession:(NSString *)session
               completion:(void (^)(uint64_t, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(0, KumoShutdownFailure());
    return;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(0, failure);
          return;
        }
        mega::MegaHandle handle = listenerApi->getMyUserHandleBinary();
        if (handle == mega::INVALID_HANDLE || handle == 0) {
          completion(0, KumoFailure(KumoMegaClientCodeMissingUserHandle,
                                    @"MEGA returned no user handle for the Session"));
          return;
        }
        completion(handle, nil);
      },
      nil, _state->accountLabel);
  api->fastLogin(session.UTF8String, listener);
}

- (void)fetchNodesWithProgress:(void (^)(KumoMegaFetchProgress *))progress
                    completion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(KumoShutdownFailure());
    return;
  }
  __block long long lastLoaded = 0;
  __block long long lastTotal = 0;
  KumoRequestListener::Update update = ^(mega::MegaRequest *request) {
    long long loaded = request->getTransferredBytes();
    long long total = request->getTotalBytes();
    if (loaded < 0) {
      return;
    }
    if (loaded > lastLoaded) {
      lastLoaded = loaded;
    }
    if (total > 0) {
      lastTotal = total;
    }
    if (progress) {
      long long shownTotal = total > 0 ? total : lastTotal;
      if (shownTotal < lastLoaded) {
        shownTotal = lastLoaded;
      }
      progress([[KumoMegaFetchProgress alloc] initWithLoaded:lastLoaded total:shownTotal]);
    }
  };
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (!failure && progress) {
          long long nodes = (long long)listenerApi->getNumNodes();
          long long total = lastTotal > 0 ? MAX(lastTotal, lastLoaded) : MAX(lastLoaded, nodes);
          if (total <= 0) {
            total = 1;
          }
          progress([[KumoMegaFetchProgress alloc] initWithLoaded:total total:total]);
        }
        completion(failure);
      },
      update, _state->accountLabel);
  api->fetchNodes(listener);
}

- (void)rootNodeWithCompletion:(void (^)(KumoMegaNode *_Nullable,
                                         KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getRootNode());
  if (!node) {
    completion(nil,
               KumoFailure(KumoMegaClientCodeNodeNotFound, @"The Cloud Drive root is missing"));
    return;
  }
  completion(KumoNode(node.get()), nil);
}

- (void)rubbishNodeWithCompletion:(void (^)(KumoMegaNode *_Nullable,
                                            KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getRubbishNode());
  if (!node) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The Rubbish Bin is missing"));
    return;
  }
  completion(KumoNode(node.get()), nil);
}

- (void)childrenOfFolderWithHandle:(uint64_t)handle
                        completion:(void (^)(NSArray<KumoMegaNode *> *_Nullable,
                                             KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> parent(api->getNodeByHandle(handle));
  if (!parent) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The folder is not in the tree"));
    return;
  }
  std::unique_ptr<mega::MegaNodeList> list(api->getChildren(parent.get()));
  NSMutableArray<KumoMegaNode *> *children = [NSMutableArray array];
  if (list) {
    for (int index = 0; index < list->size(); index++) {
      KumoMegaNode *child = KumoNode(list->get(index));
      if (child) {
        [children addObject:child];
      }
    }
  }
  completion(children, nil);
}

- (void)nodeWithHandle:(uint64_t)handle
            completion:(void (^)(KumoMegaNode *_Nullable, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  completion(KumoNode(node.get()), nil);
}

- (void)fetchImageOfKind:(KumoMegaImageKind)kind
                    node:(uint64_t)handle
             destination:(NSString *)destination
              completion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(notReady);
    return;
  }
  // getPreview has no handle overload, and the cancel calls take the node too.
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        completion(KumoFailureFromError(error));
      },
      nil, _state->accountLabel);
  if (kind == KumoMegaImageKindPreview) {
    api->getPreview(node.get(), destination.UTF8String, listener);
  } else {
    api->getThumbnail(node.get(), destination.UTF8String, listener);
  }
}

- (void)cancelImageOfKind:(KumoMegaImageKind)kind node:(uint64_t)handle {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    return;
  }
  if (kind == KumoMegaImageKindPreview) {
    api->cancelGetPreview(node.get());
  } else {
    api->cancelGetThumbnail(node.get());
  }
}

- (void)accountWithCompletion:(void (^)(KumoMegaAccount *_Nullable,
                                        KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  KumoMegaAccount *account = KumoAccount(api.get());
  if (!account) {
    completion(nil, KumoFailure(KumoMegaClientCodeMissingAccountEmail,
                                @"MEGA has no email for the Account after fetchNodes"));
    return;
  }
  completion(account, nil);
}

- (void)accountDetailsWithCompletion:(void (^)(KumoMegaAccountDetails *_Nullable,
                                               KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoSignedInFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaAccountDetails> details(request->getMegaAccountDetails());
        if (!details) {
          completion(nil, KumoFailure(KumoMegaClientCodeMissingAccountDetails,
                                      @"MEGA returned no account details"));
          return;
        }
        completion([[KumoMegaAccountDetails alloc] initWithStorageUsed:details->getStorageUsed()
                                                          storageTotal:details->getStorageMax()],
                   nil);
      },
      nil, _state->accountLabel);
  api->getAccountDetails(listener);
}

- (void)storageStateWithCompletion:(void (^)(KumoMegaStorageState,
                                             KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoSignedInFailure(api.get());
  if (notReady) {
    completion(KumoMegaStorageStateGreen, notReady);
    return;
  }
  std::unique_ptr<mega::MegaUser> user(api->getMyUser());
  if (!user) {
    completion(KumoMegaStorageStateGreen,
               KumoFailure(KumoMegaClientCodeMissingUserHandle,
                           @"MEGA has no user for the signed-in Account"));
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        // MEGA stores no STORAGE_STATE attribute while the Account is green
        // (`CommandGetUserData` removes an empty one), and the SDK itself reads
        // that absence as STORAGE_GREEN.
        if (error && error->getErrorCode() == mega::MegaError::API_ENOENT) {
          completion(KumoMegaStorageStateGreen, nil);
          return;
        }
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(KumoMegaStorageStateGreen, failure);
          return;
        }
        int value = static_cast<int>(request->getNumber());
        if (value < mega::MegaApi::STORAGE_STATE_GREEN ||
            value > mega::MegaApi::STORAGE_STATE_PAYWALL ||
            value == mega::MegaApi::STORAGE_STATE_CHANGE) {
          completion(KumoMegaStorageStateGreen,
                     KumoFailure(-1, @"MEGA reported an unknown storage state"));
          return;
        }
        completion(KumoStorageState(value), nil);
      },
      nil, _state->accountLabel);
  api->getUserAttribute(user.get(), mega::MegaApi::USER_ATTR_STORAGE_STATE, listener);
}

- (void)setStorageStateHandler:(void (^)(KumoMegaStorageState))handler {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(_state->activeMutex);
    _state->storageStateHandler = handler;
  }
  if (!_state->resumedDownloads) {
    auto *listener = new KumoResumedDownloadListener(_state.get());
    _state->resumedDownloads.reset(listener);
    api->addListener(listener);
  }
}

- (void)fileVersionsOptionWithCompletion:(void (^)(BOOL, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoSignedInFailure(api.get());
  if (notReady) {
    completion(NO, notReady);
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        // MEGA never stored the option: versioning is on by default
        // (`include/megaapi.h:22236`).
        if (error && error->getErrorCode() == mega::MegaError::API_ENOENT) {
          completion(YES, nil);
          return;
        }
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(NO, failure);
          return;
        }
        // getFlag() is true when versioning is disabled.
        completion(!request->getFlag(), nil);
      },
      nil, _state->accountLabel);
  api->getFileVersionsOption(listener);
}

- (void)setFileVersionsOption:(BOOL)enabled
                   completion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoSignedInFailure(api.get());
  if (notReady) {
    completion(notReady);
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        completion(KumoFailureFromError(error));
      },
      nil, _state->accountLabel);
  api->setFileVersionsOption(!enabled, listener);
}

- (void)createFolderWithName:(NSString *)name
                      parent:(uint64_t)parentHandle
                  completion:
                      (void (^)(KumoMegaNode *_Nullable, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> parent(api->getNodeByHandle(parentHandle));
  if (!parent) {
    completion(
        nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The parent folder is not in the tree"));
    return;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaNode> created(
            listenerApi->getNodeByHandle(request->getNodeHandle()));
        if (!created) {
          completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                      @"The created folder is not in the tree"));
          return;
        }
        completion(KumoNode(created.get()), nil);
      },
      nil, _state->accountLabel);
  api->createFolder(name.UTF8String, parent.get(), listener);
}

- (void)uploadFileAtPath:(NSString *)path
                    name:(NSString *)name
                  parent:(uint64_t)parentHandle
             cancelToken:(uint64_t)cancelToken
                progress:(void (^_Nullable)(long long, long long))progress
              completion:(void (^)(KumoMegaNode *_Nullable, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> parent(api->getNodeByHandle(parentHandle));
  if (!parent || !parent->isFolder()) {
    completion(
        nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The parent folder is not in the tree"));
    return;
  }
  std::shared_ptr<mega::MegaCancelToken> token(mega::MegaCancelToken::createInstance());
  {
    std::lock_guard<std::mutex> lock(_state->uploadsMutex);
    _state->uploads[cancelToken] = token;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoTransferListener(
      nil, progress, ^(mega::MegaTransfer *transfer, mega::MegaError *error) {
        // The block keeps the client, and so its uploads map, until the
        // transfer finishes.
        {
          std::lock_guard<std::mutex> lock(self->_state->uploadsMutex);
          self->_state->uploads.erase(cancelToken);
        }
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaNode> node(
            listenerApi->getNodeByHandle(transfer->getNodeHandle()));
        if (!node) {
          completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                      @"The uploaded file is not in the tree"));
          return;
        }
        completion(KumoNode(node.get()), nil);
      });
  // The options carry what the deprecated overload took as arguments; both end
  // in the same MegaApiImpl::startUpload (src/megaapi.cpp:3838-3901).
  mega::MegaUploadOptions options;
  options.fileName = name.UTF8String;
  options.appData = _state->runID.UTF8String;
  api->startUpload(path.UTF8String, parent.get(), token.get(), &options, listener);
}

- (void)cancelUploadWithToken:(uint64_t)cancelToken {
  std::shared_ptr<mega::MegaCancelToken> token;
  {
    std::lock_guard<std::mutex> lock(_state->uploadsMutex);
    auto found = _state->uploads.find(cancelToken);
    if (found != _state->uploads.end()) {
      token = found->second;
    }
  }
  if (token) {
    token->cancel();
  }
}

- (void)versionsOfNodeWithHandle:(uint64_t)handle
                      completion:(void (^)(NSArray<KumoMegaNode *> *_Nullable,
                                           KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  std::unique_ptr<mega::MegaNodeList> versions(api->getVersions(node.get()));
  NSMutableArray<KumoMegaNode *> *result = [NSMutableArray array];
  for (int index = 0; versions && index < versions->size(); index++) {
    KumoMegaNode *version = KumoNode(versions->get(index));
    if (version) {
      [result addObject:version];
    }
  }
  completion(result, nil);
}

- (void)renameNodeWithHandle:(uint64_t)handle
                        name:(NSString *)name
                  completion:
                      (void (^)(KumoMegaNode *_Nullable, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaNode> renamed(
            listenerApi->getNodeByHandle(request->getNodeHandle()));
        if (!renamed) {
          completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                      @"The renamed node is not in the tree"));
          return;
        }
        completion(KumoNode(renamed.get()), nil);
      },
      nil, _state->accountLabel);
  api->renameNode(node.get(), name.UTF8String, listener);
}

- (void)moveNodeWithHandle:(uint64_t)handle
                    parent:(uint64_t)parentHandle
                completion:
                    (void (^)(KumoMegaNode *_Nullable, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  std::unique_ptr<mega::MegaNode> parent(api->getNodeByHandle(parentHandle));
  if (!parent || !parent->isFolder()) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                @"The destination folder is not in the tree"));
    return;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaNode> moved(
            listenerApi->getNodeByHandle(request->getNodeHandle()));
        if (!moved) {
          completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                      @"The moved node is not in the tree"));
          return;
        }
        completion(KumoNode(moved.get()), nil);
      },
      nil, _state->accountLabel);
  api->moveNode(node.get(), parent.get(), listener);
}

- (void)copyNodeWithHandle:(uint64_t)handle
                    parent:(uint64_t)parentHandle
                      name:(NSString *)name
                completion:
                    (void (^)(KumoMegaNode *_Nullable, KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(nil, notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  std::unique_ptr<mega::MegaNode> parent(api->getNodeByHandle(parentHandle));
  if (!parent || !parent->isFolder()) {
    completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                @"The destination folder is not in the tree"));
    return;
  }
  mega::MegaApi *listenerApi = api.get();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaNode> copied(
            listenerApi->getNodeByHandle(request->getNodeHandle()));
        if (!copied) {
          completion(nil, KumoFailure(KumoMegaClientCodeNodeNotFound,
                                      @"The copied node is not in the tree"));
          return;
        }
        completion(KumoNode(copied.get()), nil);
      },
      nil, _state->accountLabel);
  api->copyNode(node.get(), parent.get(), name.UTF8String, listener);
}

- (NSString *)fingerprintOfFileAtPath:(NSString *)path {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return nil;
  }
  std::unique_ptr<char[]> fingerprint(api->getFingerprint(path.UTF8String));
  if (!fingerprint) {
    return nil;
  }
  return @(fingerprint.get());
}

- (void)removeNodeWithHandle:(uint64_t)handle
                  completion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node) {
    completion(KumoFailure(KumoMegaClientCodeNodeNotFound, @"The node is not in the tree"));
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        completion(KumoFailureFromError(error));
      },
      nil, _state->accountLabel);
  api->remove(node.get(), listener);
}

- (void)setNodeEventHandler:(KumoMegaNodeEventHandler)handler {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(_state->changeMutex);
    _state->nodeChangeHandler = handler;
  }
  if (!_state->nodeChanges) {
    auto *listener = new KumoNodeChangeListener(_state.get());
    _state->nodeChanges.reset(listener);
    api->addListener(listener);
  }
}

- (void)catchupWithCompletion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(KumoShutdownFailure());
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        completion(KumoFailureFromError(error));
      },
      nil, _state->accountLabel);
  api->catchup(listener);
}

- (void)reloadWithCompletion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(KumoShutdownFailure());
    return;
  }
  // The next fetchNodes must skip the local cache and read the tree from the
  // servers, exactly as the SDK's own API_ETOOMANY reload does.
  api->invalidateCache();
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        completion(KumoFailureFromError(error));
      },
      nil, _state->accountLabel);
  api->fetchNodes(listener);
}

- (void)currentSessionUserAgentWithCompletion:(void (^)(NSString *_Nullable,
                                                        KumoMegaFailure *_Nullable))completion {
  [self sessionsWithCompletion:^(NSArray<KumoMegaSession *> *sessions, KumoMegaFailure *failure) {
    if (failure) {
      completion(nil, failure);
      return;
    }
    for (KumoMegaSession *session in sessions) {
      if (!session.current) {
        continue;
      }
      if (session.userAgent.length == 0) {
        completion(nil, KumoFailure(KumoMegaClientCodeMissingUserAgent,
                                    @"The current session row has no user agent"));
        return;
      }
      completion(session.userAgent, nil);
      return;
    }
    completion(
        nil,
        KumoFailure(KumoMegaClientCodeSessionRowMissing,
                    [NSString stringWithFormat:@"The session list has %lu rows and none is current",
                                               (unsigned long)sessions.count]));
  }];
}

- (void)sessionsWithCompletion:(void (^)(NSArray<KumoMegaSession *> *_Nullable,
                                         KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(nil, KumoShutdownFailure());
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *request, mega::MegaError *error) {
        KumoMegaFailure *failure = KumoFailureFromError(error);
        if (failure) {
          completion(nil, failure);
          return;
        }
        std::unique_ptr<mega::MegaAccountDetails> details(request->getMegaAccountDetails());
        NSMutableArray<KumoMegaSession *> *sessions = [NSMutableArray array];
        if (details) {
          for (int index = 0; index < details->getNumSessions(); index++) {
            std::unique_ptr<mega::MegaAccountSession> session(details->getSession(index));
            if (!session) {
              continue;
            }
            char *userAgent = session->getUserAgent();
            NSString *agent = userAgent ? @(userAgent) : @"";
            delete[] userAgent;
            NSDate *created = [NSDate
                dateWithTimeIntervalSince1970:(NSTimeInterval)session->getCreationTimestamp()];
            [sessions addObject:[[KumoMegaSession alloc] initWithUserAgent:agent
                                                              creationDate:created
                                                                   current:session->isCurrent()
                                                                     alive:session->isAlive()]];
          }
        }
        completion(sessions, nil);
      },
      nil, _state->accountLabel);
  api->getExtendedAccountDetails(true, false, false, listener);
}

- (void)startDownloadOfNode:(uint64_t)handle
                 identifier:(NSString *)identifier
                destination:(NSString *)destination
                   progress:(void (^)(KumoMegaTransferProgress *))progress
                 completion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node || node->isFolder()) {
    completion(KumoFailure(KumoMegaClientCodeNodeNotFound, @"The file is not in the tree"));
    return;
  }

  KumoMegaClientState *state = _state.get();
  const std::string runID(identifier.UTF8String);
  std::shared_ptr<mega::MegaCancelToken> token(mega::MegaCancelToken::createInstance(),
                                               [](mega::MegaCancelToken *value) { delete value; });
  {
    std::lock_guard<std::mutex> lock(state->downloadsMutex);
    state->downloads[runID] = token;
  }
  __block int transferTag = 0;
  auto *listener = new KumoTransferListener(
      ^(int tag) {
        transferTag = tag;
        std::lock_guard<std::mutex> lock(state->activeMutex);
        // Keep the first active transfer for the node; a duplicate start that
        // comes later must not replace it.
        state->activeDownloadTags.emplace(handle, tag);
      },
      ^(long long transferred, long long total) {
        if (progress) {
          progress([[KumoMegaTransferProgress alloc] initWithTransferred:transferred total:total]);
        }
      },
      ^(mega::MegaTransfer *transfer, mega::MegaError *error) {
        {
          std::lock_guard<std::mutex> lock(state->activeMutex);
          auto it = state->activeDownloadTags.find(handle);
          if (it != state->activeDownloadTags.end() && it->second == transferTag) {
            state->activeDownloadTags.erase(it);
          }
        }
        {
          std::lock_guard<std::mutex> lock(state->downloadsMutex);
          auto it = state->downloads.find(runID);
          if (it != state->downloads.end() && it->second == token) {
            state->downloads.erase(it);
          }
        }
        KumoMegaFailure *failure = nil;
        if (transfer && transfer->getState() == mega::MegaTransfer::STATE_CANCELLED) {
          failure = KumoFailure(KumoMegaClientCodeCancelled, @"Download cancelled");
        } else {
          failure = KumoFailureFromError(error);
        }
        completion(failure);
      });
  api->startDownload(node.get(), destination.UTF8String, NULL, state->runID.UTF8String, false,
                     token.get(), mega::MegaTransfer::COLLISION_CHECK_FINGERPRINT,
                     mega::MegaTransfer::COLLISION_RESOLUTION_OVERWRITE, false, listener);
}

- (void)cancelDownloadWithIdentifier:(NSString *)identifier {
  KumoMegaClientState *state = _state.get();
  std::shared_ptr<mega::MegaCancelToken> token;
  {
    std::lock_guard<std::mutex> lock(state->downloadsMutex);
    auto it = state->downloads.find(identifier.UTF8String);
    if (it == state->downloads.end()) {
      return;
    }
    token = it->second;
  }
  // The shared_ptr keeps the token alive even if the finish block erases it
  // before cancel() returns.
  token->cancel();
}

- (void)startStreamingOfNode:(uint64_t)handle
                      offset:(long long)offset
                      length:(long long)length
                  identifier:(NSString *)identifier
                        data:(BOOL (^)(long long, NSData *))data
                  completion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  KumoMegaFailure *notReady = KumoReadFailure(api.get());
  if (notReady) {
    completion(notReady);
    return;
  }
  std::unique_ptr<mega::MegaNode> node(api->getNodeByHandle(handle));
  if (!node || node->isFolder()) {
    completion(KumoFailure(KumoMegaClientCodeNodeNotFound, @"The file is not in the tree"));
    return;
  }

  KumoMegaClientState *state = _state.get();
  const std::string runID(identifier.UTF8String);
  auto *listener = new KumoStreamListener(
      offset,
      ^(int tag) {
        bool cancelled = false;
        {
          std::lock_guard<std::mutex> lock(state->streamsMutex);
          state->streamTags[runID] = tag;
          cancelled = state->cancelledStreams.erase(runID) > 0;
        }
        if (cancelled) {
          std::shared_ptr<mega::MegaApi> api = KumoApi(state);
          if (api) {
            api->cancelTransferByTag(tag);
          }
        }
      },
      ^BOOL(long long position, NSData *bytes) {
        return data ? data(position, bytes) : NO;
      },
      ^(mega::MegaTransfer *transfer, mega::MegaError *error) {
        {
          std::lock_guard<std::mutex> lock(state->streamsMutex);
          auto it = state->streamTags.find(runID);
          if (it != state->streamTags.end() && transfer && it->second == transfer->getTag()) {
            state->streamTags.erase(it);
          }
          state->cancelledStreams.erase(runID);
        }
        KumoMegaFailure *failure = nil;
        if (transfer && transfer->getState() == mega::MegaTransfer::STATE_CANCELLED) {
          failure = KumoFailure(KumoMegaClientCodeCancelled, @"Stream cancelled");
        } else {
          failure = KumoFailureFromError(error);
        }
        completion(failure);
      });
  api->startStreaming(node.get(), offset, length, listener);
}

- (void)cancelStreamingWithIdentifier:(NSString *)identifier {
  KumoMegaClientState *state = _state.get();
  int tag = 0;
  {
    std::lock_guard<std::mutex> lock(state->streamsMutex);
    auto it = state->streamTags.find(identifier.UTF8String);
    if (it == state->streamTags.end()) {
      state->cancelledStreams.insert(identifier.UTF8String);
      return;
    }
    tag = it->second;
  }
  std::shared_ptr<mega::MegaApi> api = KumoApi(state);
  if (api) {
    api->cancelTransferByTag(tag);
  }
}

- (void)setResumedDownloadHandler:(void (^)(NSString *, uint64_t, long long, BOOL,
                                            KumoMegaFailure *))finish
                         progress:(void (^)(uint64_t, long long, long long))progress {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(_state->activeMutex);
    _state->activeFinish = finish;
    _state->activeProgress = progress;
  }
  if (!_state->resumedDownloads) {
    auto *listener = new KumoResumedDownloadListener(_state.get());
    _state->resumedDownloads.reset(listener);
    api->addListener(listener);
  }
}

- (BOOL)hasActiveDownloadOfNode:(uint64_t)handle {
  std::lock_guard<std::mutex> lock(_state->activeMutex);
  return _state->activeDownloadTags.find(handle) != _state->activeDownloadTags.end();
}

- (void)setResumedUploadHandler:(void (^)(NSString *, NSString *, uint64_t, long long,
                                          long long))start
                       progress:(void (^)(NSString *, long long, long long))progress
                         finish:(void (^)(NSString *, uint64_t, long long, BOOL,
                                          KumoMegaFailure *))finish {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(_state->activeMutex);
    _state->resumedUploadStart = [start copy];
    _state->resumedUploadProgress = [progress copy];
    _state->resumedUploadFinish = [finish copy];
  }
  if (!_state->resumedUploads) {
    auto *listener = new KumoResumedUploadListener(_state.get());
    _state->resumedUploads.reset(listener);
    api->addListener(listener);
  }
}

- (BOOL)hasActiveUploadAtPath:(NSString *)path {
  std::string key(path.UTF8String);
  std::lock_guard<std::mutex> lock(_state->activeMutex);
  return _state->activeUploadPaths.find(key) != _state->activeUploadPaths.end();
}

- (BOOL)cancelActiveUploadAtPath:(NSString *)path {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return NO;
  }
  int tag = -1;
  {
    std::string key(path.UTF8String);
    std::lock_guard<std::mutex> lock(_state->activeMutex);
    auto found = _state->activeUploadTags.find(key);
    if (found == _state->activeUploadTags.end()) {
      return NO;
    }
    tag = found->second;
  }
  api->cancelTransferByTag(tag);
  return YES;
}

- (BOOL)setUploadSpeedLimit:(long long)bytesPerSecond {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return NO;
  }
  return api->setMaxUploadSpeed(bytesPerSecond);
}

- (BOOL)setDownloadSpeedLimit:(long long)bytesPerSecond {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return NO;
  }
  return api->setMaxDownloadSpeed(bytesPerSecond);
}

- (void)setUploadsPaused:(BOOL)paused {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return;
  }
  api->pauseTransfers(paused, mega::MegaTransfer::TYPE_UPLOAD, nullptr);
}

- (void)shutdown {
  // Destroying the client joins its thread and commits the transfer cache, so
  // the next start can resume an upload where it stopped. Take the state's
  // owner under the same mutex every call uses, then release it after the
  // lock; the destructor joins the SDK thread.
  std::shared_ptr<mega::MegaApi> api;
  {
    std::lock_guard<std::mutex> lock(_state->apiMutex);
    api = std::move(_state->api);
  }
}

- (BOOL)cancelActiveDownloadOfNode:(uint64_t)handle {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    return NO;
  }
  int tag = -1;
  {
    std::lock_guard<std::mutex> lock(_state->activeMutex);
    auto it = _state->activeDownloadTags.find(handle);
    if (it == _state->activeDownloadTags.end()) {
      return NO;
    }
    tag = it->second;
  }
  api->cancelTransferByTag(tag);
  return YES;
}

- (void)retryPendingConnectionsWithCompletion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(KumoShutdownFailure());
    return;
  }
  auto *listener = new KumoRequestListener(^(mega::MegaRequest *, mega::MegaError *error) {
    completion(KumoFailureFromError(error));
  });
  api->retryPendingConnections(false, false, listener);
}

- (void)logoutWithCompletion:(void (^)(KumoMegaFailure *_Nullable))completion {
  std::shared_ptr<mega::MegaApi> api = KumoApi(_state.get());
  if (!api) {
    completion(KumoShutdownFailure());
    return;
  }
  auto *listener = new KumoRequestListener(
      ^(mega::MegaRequest *, mega::MegaError *error) {
        completion(KumoFailureFromError(error));
      },
      nil, _state->accountLabel);
  api->logout(listener);
}

@end

@implementation KumoMegaLogging

+ (void)startWithHandler:(KumoMegaLogHandler)handler {
  KumoConfigureSDKLogging();
  std::lock_guard<std::mutex> lock(g_loggerMutex);
  if (g_logger) {
    mega::MegaApi::removeLoggerObject(g_logger);
    // The SDK may already be inside this logger on another thread; leaking it
    // is cheaper than a use-after-free.
    g_logger = nullptr;
  }
  g_logger = new KumoMegaLogger(handler);
  mega::MegaApi::addLoggerObject(g_logger);
}

+ (void)stop {
  std::lock_guard<std::mutex> lock(g_loggerMutex);
  if (!g_logger) {
    return;
  }
  mega::MegaApi::removeLoggerObject(g_logger);
  g_logger = nullptr;
}

+ (void)setLevel:(KumoMegaLogLevel)level {
  mega::MegaApi::setLogLevel(level == KumoMegaLogLevelDebug ? mega::MegaApi::LOG_LEVEL_DEBUG
                                                            : mega::MegaApi::LOG_LEVEL_INFO);
}

@end
