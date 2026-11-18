#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class KumoMegaNode;

/// Receives one node event. MEGA calls it synchronously on its SDK thread, so
/// the app can write its journal before MEGA commits the sequence number
/// (ADR-0004).
typedef NS_ENUM(NSInteger, KumoMegaNodeEventKind) {
  KumoMegaNodeEventKindChanges = 0,
  /// `EVENT_RELOADING`: the server is about to reload the whole tree.
  KumoMegaNodeEventKindReloading = 1,
  /// The `NULL` node list that ends every full fetch, including a routine
  /// resume and a reload.
  KumoMegaNodeEventKindBatchEnded = 2,
};
typedef void (^KumoMegaNodeEventHandler)(KumoMegaNodeEventKind kind,
                                         NSArray<KumoMegaNode *> *_Nullable nodes);

typedef NS_ENUM(NSInteger, KumoMegaNodeKind) {
  KumoMegaNodeKindFile = 0,
  KumoMegaNodeKindFolder = 1,
};

/// Kumo's own failure codes, in the range MEGA's API does not use. Each names
/// one state so a caller can tell them apart; only MEGA's API_ESID means an
/// ended Session.
typedef NS_ENUM(NSInteger, KumoMegaClientCode) {
  KumoMegaClientCodeNotSignedIn = -1000,
  KumoMegaClientCodeNodesNotFetched = -1001,
  KumoMegaClientCodeNodeNotFound = -1002,
  /// `login` completed but `dumpSession` produced no Session string.
  KumoMegaClientCodeMissingSessionKey = -1003,
  /// `fastLogin` completed but the client has no user handle.
  KumoMegaClientCodeMissingUserHandle = -1004,
  /// The session list has no row for this client.
  KumoMegaClientCodeSessionRowMissing = -1005,
  /// `fetchNodes` completed but MEGA has no email for the Account.
  KumoMegaClientCodeMissingAccountEmail = -1006,
  /// A session-list row carried no user agent.
  KumoMegaClientCodeMissingUserAgent = -1007,
  /// The transfer ended because Kumo cancelled it.
  KumoMegaClientCodeCancelled = -1009,
  /// `getAccountDetails` completed but returned no details.
  KumoMegaClientCodeMissingAccountDetails = -1010,
};

/// MEGA's storage state (`MegaApi::STORAGE_STATE_*`).
typedef NS_ENUM(NSInteger, KumoMegaStorageState) {
  KumoMegaStorageStateGreen = 0,
  KumoMegaStorageStateOrange = 1,
  KumoMegaStorageStateRed = 2,
  KumoMegaStorageStatePaywall = 4,
};

/// The two images MEGA keeps for a file. A node without the requested one fails
/// its fetch with `API_ENOENT` (`include/megaapi.h:15401-15490`).
typedef NS_ENUM(NSInteger, KumoMegaImageKind) {
  KumoMegaImageKindThumbnail = 0,
  KumoMegaImageKindPreview = 1,
};

/// A copied snapshot of one MEGA node. The SDK's node is released before this
/// leaves the layer.
@interface KumoMegaNode : NSObject
@property (nonatomic, readonly) uint64_t handle;
/// INVALID_HANDLE for the Cloud Drive root.
@property (nonatomic, readonly) uint64_t parentHandle;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) KumoMegaNodeKind kind;
@property (nonatomic, readonly) long long size;
@property (nonatomic, copy, readonly) NSDate *creationDate;
@property (nonatomic, copy, readonly) NSDate *modificationDate;
@property (nonatomic, copy, readonly, nullable) NSString *fingerprint;
/// True only for a node reported by `onNodesUpdate` as removed. It is the
/// handle that matters then; the other fields may be empty.
@property (nonatomic, readonly) BOOL removed;
@end

@interface KumoMegaAccount : NSObject
@property (nonatomic, readonly) uint64_t userHandle;
@property (nonatomic, copy, readonly) NSString *email;
@end

/// The storage figures MEGA reports for an Account.
@interface KumoMegaAccountDetails : NSObject
@property (nonatomic, readonly) long long storageUsed;
@property (nonatomic, readonly) long long storageTotal;
@end

/// One row of MEGA's session list.
@interface KumoMegaSession : NSObject
@property (nonatomic, copy, readonly) NSString *userAgent;
@property (nonatomic, copy, readonly) NSDate *creationDate;
@property (nonatomic, readonly) BOOL current;
@property (nonatomic, readonly) BOOL alive;
@end

@interface KumoMegaFetchProgress : NSObject
@property (nonatomic, readonly) long long loaded;
@property (nonatomic, readonly) long long total;
@end

/// Bytes a file download has written and the size it is heading for.
@interface KumoMegaTransferProgress : NSObject
@property (nonatomic, readonly) long long transferred;
@property (nonatomic, readonly) long long total;
@end

/// A MEGA error code with the SDK's text, or one of `KumoMegaClientCode`.
@interface KumoMegaFailure : NSObject
@property (nonatomic, readonly) NSInteger code;
@property (nonatomic, copy, readonly) NSString *message;
@end

/// A MEGA log level Kumo uses. Info is the production level; debug is what the
/// Verbose logging switch will raise it to. There is deliberately no max.
typedef NS_ENUM(NSInteger, KumoMegaLogLevel) {
  KumoMegaLogLevelInfo = 3,
  KumoMegaLogLevelDebug = 4,
};

/// Receives one SDK line. It runs synchronously on the SDK's logging thread, so
/// the handler must only queue. `account` is non-nil when the line came from a
/// registered client's worker thread.
typedef void (^KumoMegaLogHandler)(NSString *time, NSInteger level, NSString *source,
                                   NSString *message, NSString *_Nullable account);

/// Kumo's bridge to the MEGA SDK's process-wide logger (ADR-0011).
@interface KumoMegaLogging : NSObject

/// Sets info, no JSON payloads and no network logging, then registers the
/// handler. Calling it again replaces the handler.
+ (void)startWithHandler:(KumoMegaLogHandler)handler;

/// Removes the handler. The logger object stays alive because the SDK may
/// already be inside a callback.
+ (void)stop;

/// The level the app and the future Verbose logging switch share.
+ (void)setLevel:(KumoMegaLogLevel)level;

@end

/// What Kumo's graphics processor asks a renderer for. It mirrors
/// `mega::MegaGfxProcessor` (`include/megaapi.h:172-320`) so the Objective-C++
/// processor can forward each call without deciding anything itself.
///
/// The SDK calls one file at a time on its own graphics thread, between
/// `readFileNamed:atPath:` and `freeImage`.
@protocol KumoMegaGfxRenderer <NSObject>

/// Reads one file and renders it. `name` is the cloud name, which carries the
/// file's extension; `path` is the upload's staged clone, which doesn't.
- (BOOL)readFileNamed:(NSString *)name atPath:(NSString *)path;
/// The rendered image's width, or 0 when no image is loaded.
- (NSInteger)imageWidth;
/// The rendered image's height, or 0 when no image is loaded.
- (NSInteger)imageHeight;
/// Scales the image to `width` by `height`, cuts (`px`, `py`, `rw`, `rh`) and
/// encodes it. `allowsPNG` is the SDK's `GFX_HINT_FORMAT_PNG`.
- (nullable NSData *)imageDataForWidth:(NSInteger)width
                                height:(NSInteger)height
                                    px:(NSInteger)px
                                    py:(NSInteger)py
                                    rw:(NSInteger)rw
                                    rh:(NSInteger)rh
                             allowsPNG:(BOOL)allowsPNG;
/// Releases the current image.
- (void)freeImage;
/// The extension list the SDK's `supportedImageFormats` reads: `.jpg.png.`.
- (NSString *)imageFormats;
/// The extension list the SDK's `supportedVideoFormats` reads.
- (NSString *)videoFormats;

@end

/// One Account's MegaApi. Kumo constructs it here instead of through MEGA's
/// Objective-C bindings, so it can hand it Kumo's graphics processor
/// (ADR-0019). The user agent is `Kumo/<version> (macOS <version>)`.
@interface KumoMegaClient : NSObject

/// The user agent every MegaApi Kumo constructs sends: `Kumo/<version>
/// (macOS <version>)`. MEGA appends its own platform and MegaClient suffix.
+ (NSString *)userAgent;

/// The exact user agent this client sends, including MEGA's own suffix.
- (NSString *)clientUserAgent;

- (instancetype)initWithBasePath:(NSString *)basePath;

/// `accountLabel` is a non-personal identifier such as `account-06ea9fe1`. It
/// becomes the SDK's logging name and labels lines logged on this client's
/// worker thread.
- (instancetype)initWithBasePath:(NSString *)basePath
                    accountLabel:(nullable NSString *)accountLabel;

/// `gfx` becomes this client's `MegaGfxProcessor`; nil builds a MegaApi with no
/// processor, so the SDK makes no images for its uploads or downloads. The
/// client keeps `gfx` alive until after its `MegaApi` has joined the graphics
/// thread, so a render in progress at teardown finishes before `gfx` dies.
- (instancetype)initWithBasePath:(NSString *)basePath
                    accountLabel:(nullable NSString *)accountLabel
                             gfx:(nullable id<KumoMegaGfxRenderer>)gfx NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// MEGA's `login`, or `multiFactorAuthLogin` when `code` is not empty. A
/// two-factor Account answers a sign-in without a code with
/// `API_EMFAREQUIRED` (-26), and MEGA's clients read `API_EMFAREQUIRED`,
/// `API_EFAILED` (-5) and `API_EEXPIRED` (-8) after a two-factor login as a
/// refused code (`docs/research/mega-two-factor.md`). The layer sends the code
/// as given and decides nothing; the adapter maps the answer.
- (void)signInWithEmail:(NSString *)email
               password:(NSString *)password
                   code:(nullable NSString *)code
             completion:(void (^)(NSString *_Nullable session, KumoMegaAccount *_Nullable account,
                                  KumoMegaFailure *_Nullable failure))completion;

/// MEGA's `fastLogin` with a session from `signInWithEmail:password:code:completion:`.
/// Returns the Account's user handle; MEGA's email arrives with `fetchNodes`.
- (void)resumeWithSession:(NSString *)session
               completion:
                   (void (^)(uint64_t userHandle, KumoMegaFailure *_Nullable failure))completion;

/// MEGA's `fetchNodes`. `progress` receives the SDK's response counts.
- (void)fetchNodesWithProgress:(void (^)(KumoMegaFetchProgress *progress))progress
                    completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

- (void)rootNodeWithCompletion:(void (^)(KumoMegaNode *_Nullable node,
                                         KumoMegaFailure *_Nullable failure))completion;
/// MEGA's `getRubbishNode`: the Account's Rubbish Bin, the root Finder shows as
/// the Drive's Trash.
- (void)rubbishNodeWithCompletion:(void (^)(KumoMegaNode *_Nullable node,
                                            KumoMegaFailure *_Nullable failure))completion;
- (void)childrenOfFolderWithHandle:(uint64_t)handle
                        completion:(void (^)(NSArray<KumoMegaNode *> *_Nullable children,
                                             KumoMegaFailure *_Nullable failure))completion;
- (void)nodeWithHandle:(uint64_t)handle
            completion:(void (^)(KumoMegaNode *_Nullable node,
                                 KumoMegaFailure *_Nullable failure))completion;
- (void)accountWithCompletion:(void (^)(KumoMegaAccount *_Nullable account,
                                        KumoMegaFailure *_Nullable failure))completion;

/// MEGA's storage figures for the Account, requested from MEGA.
- (void)accountDetailsWithCompletion:(void (^)(KumoMegaAccountDetails *_Nullable details,
                                               KumoMegaFailure *_Nullable failure))completion;

/// MEGA's storage state for the Account, read from the `STORAGE_STATE` user
/// attribute MEGA keeps for it.
- (void)storageStateWithCompletion:(void (^)(KumoMegaStorageState state,
                                             KumoMegaFailure *_Nullable failure))completion;

/// Receives MEGA's `EVENT_STORAGE` state changes on the SDK thread.
- (void)setStorageStateHandler:(void (^)(KumoMegaStorageState state))handler;

/// MEGA's account-wide file versioning option. Enabled when MEGA has never
/// stored it, which the SDK reports as API_ENOENT (`include/megaapi.h:22236`).
- (void)fileVersionsOptionWithCompletion:(void (^)(BOOL enabled,
                                                   KumoMegaFailure *_Nullable failure))completion;

/// Sets the account-wide file versioning option.
- (void)setFileVersionsOption:(BOOL)enabled
                   completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

- (void)createFolderWithName:(NSString *)name
                      parent:(uint64_t)parentHandle
                  completion:(void (^)(KumoMegaNode *_Nullable folder,
                                       KumoMegaFailure *_Nullable failure))completion;

/// Uploads a local file under `parent`, reporting the bytes MEGA has taken. A
/// file of the same name in `parent` becomes the new Version of that file, or
/// replaces it when versioning is off.
- (void)uploadFileAtPath:(NSString *)path
                    name:(NSString *)name
                  parent:(uint64_t)parentHandle
             cancelToken:(uint64_t)cancelToken
                progress:(void (^_Nullable)(long long transferred, long long total))progress
              completion:(void (^)(KumoMegaNode *_Nullable node,
                                   KumoMegaFailure *_Nullable failure))completion;

/// Stops the upload whose cancel token is `cancelToken`. The token stays alive
/// until the transfer's finish, as the SDK requires.
- (void)cancelUploadWithToken:(uint64_t)cancelToken;

/// Writes MEGA's image for the node to `destination`, as MEGA stores it: JPEG,
/// PNG or WebP, with the SDK's padding after it. A file MEGA holds no image of
/// that kind for fails with `API_ENOENT` (-9).
- (void)fetchImageOfKind:(KumoMegaImageKind)kind
                    node:(uint64_t)handle
             destination:(NSString *)destination
              completion:(void (^)(KumoMegaFailure *_Nullable failure))completion
    NS_SWIFT_NAME(fetchImage(ofKind:node:destination:completion:));

/// Drops a pending image fetch for the node and kind. It does nothing when none
/// runs.
- (void)cancelImageOfKind:(KumoMegaImageKind)kind
                     node:(uint64_t)handle NS_SWIFT_NAME(cancelImage(ofKind:node:));

/// All Versions of a file, current first, as MEGA's `getVersions` reports them.
- (void)versionsOfNodeWithHandle:(uint64_t)handle
                      completion:(void (^)(NSArray<KumoMegaNode *> *_Nullable versions,
                                           KumoMegaFailure *_Nullable failure))completion;

/// Renames a node in place, keeping its handle.
- (void)renameNodeWithHandle:(uint64_t)handle
                        name:(NSString *)name
                  completion:(void (^)(KumoMegaNode *_Nullable node,
                                       KumoMegaFailure *_Nullable failure))completion;

/// Moves a node inside the Account's own trees, keeping its handle.
- (void)moveNodeWithHandle:(uint64_t)handle
                    parent:(uint64_t)parentHandle
                completion:(void (^)(KumoMegaNode *_Nullable node,
                                     KumoMegaFailure *_Nullable failure))completion;

/// Deletes the node and its descendants for good, never to the Rubbish Bin.
- (void)removeNodeWithHandle:(uint64_t)handle
                  completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

/// Copies a node on the server into `parent` under `name`. The SDK resolves
/// the file the copy replaces by that name when it commits, so a copy under an
/// existing file's name becomes its new Version and a copy under a free name is
/// a new file with no Version chain. The answer is the copy's node.
- (void)copyNodeWithHandle:(uint64_t)handle
                    parent:(uint64_t)parentHandle
                      name:(NSString *)name
                completion:(void (^)(KumoMegaNode *_Nullable node,
                                     KumoMegaFailure *_Nullable failure))completion;

/// MEGA's fingerprint for the local file, the value a node's `c` attribute
/// holds: four CRC32s and the file's modification time.
- (nullable NSString *)fingerprintOfFileAtPath:(NSString *)path;

/// Receives every node-feed event on the SDK thread, including a reload's
/// `EVENT_RELOADING` and the `NULL` that ends any full fetch. Setting it
/// replaces the previous handler; the first call installs the listener.
- (void)setNodeEventHandler:(KumoMegaNodeEventHandler)handler;

/// MEGA's `catchup`. It completes only when the SDK is up to date and has no
/// timeout of its own, so the caller bounds it
/// (`docs/research/mega-sdk-resume-and-accounts.md`).
- (void)catchupWithCompletion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

/// Forces the whole tree to be read from the servers, as the SDK's own
/// `API_ETOOMANY` reload does: `invalidateCache` makes `fetchNodes` set
/// `forceLoadFromServers` (`src/megaapi_impl.cpp:23124-23142`,
/// `src/megaclient.cpp:16466-16469`). The SDK reports a `NULL` node batch
/// after the request completes. It sends no `EVENT_RELOADING`; only a server
/// error does (`src/megaclient.cpp:26177-26197`).
- (void)reloadWithCompletion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

/// Downloads the file to `destination`, which is a full file path. The SDK
/// keeps its own transfer cache, so a later request for the same file resumes
/// a partial download.
/// Downloads the file to `destination` for one run `identifier`. Each run has
/// its own cancel token, so a stale cancel or completion never touches a newer
/// download of the same node.
- (void)startDownloadOfNode:(uint64_t)handle
                 identifier:(NSString *)identifier
                destination:(NSString *)destination
                   progress:(void (^)(KumoMegaTransferProgress *progress))progress
                 completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

/// Cancels the run `identifier` started. It does nothing when that run ended.
- (void)cancelDownloadWithIdentifier:(NSString *)identifier;

/// Streams `length` bytes from `offset` without writing a file. Each buffer
/// reaches `data` on the SDK thread, in file order, with its position in the
/// file; returning NO ends the read. The completion runs once the read ends.
- (void)startStreamingOfNode:(uint64_t)handle
                      offset:(long long)offset
                      length:(long long)length
                  identifier:(NSString *)identifier
                        data:(BOOL (^)(long long offset, NSData *data))data
                  completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

/// Cancels the streamed read `identifier` started. It does nothing when that
/// read ended or has not reached the SDK thread yet.
- (void)cancelStreamingWithIdentifier:(NSString *)identifier;

/// Reports the SDK's own downloads (resumed from its cache after a restart, or
/// still active from one): their byte progress and their finish. A new call
/// joins an active one instead of starting a duplicate, which the SDK refuses
/// with API_EEXIST.
- (void)setResumedDownloadHandler:(void (^)(NSString *path, uint64_t handle, long long size,
                                            BOOL cancelled,
                                            KumoMegaFailure *_Nullable failure))finish
                         progress:(void (^)(uint64_t handle, long long transferred,
                                            long long total))progress;

/// Whether the SDK is already downloading the node outside this run's calls.
- (BOOL)hasActiveDownloadOfNode:(uint64_t)handle;

/// Reports uploads the SDK resumed from its cache after a restart: their start
/// with the bytes already sent, their progress, and their finish. They have no
/// per-transfer listener, so the app learns of them here.
- (void)setResumedUploadHandler:(void (^)(NSString *path, NSString *name, uint64_t parent,
                                          long long transferred, long long total))start
                       progress:(void (^)(NSString *path, long long transferred,
                                          long long total))progress
                         finish:(void (^)(NSString *path, uint64_t node, long long total,
                                          BOOL cancelled,
                                          KumoMegaFailure *_Nullable failure))finish;

/// Whether the SDK is uploading `path` outside a call in this process.
- (BOOL)hasActiveUploadAtPath:(NSString *)path;

/// Cancels that upload. Returns NO when it sent no cancel, because the client
/// is shut down or no transfer runs at `path`: no finish callback follows then.
- (BOOL)cancelActiveUploadAtPath:(NSString *)path;

/// Caps upload speed in bytes per second; <= 0 means unlimited.
- (BOOL)setUploadSpeedLimit:(long long)bytesPerSecond;

/// Caps download speed in bytes per second; <= 0 means unlimited. Kumo Dev's
/// TRANSFER-5 uses it to keep a download observable before Cancel.
- (BOOL)setDownloadSpeedLimit:(long long)bytesPerSecond;

/// Pauses or resumes every upload. Kumo Dev's UPLOAD-4 throttle uses it when
/// the SDK's own speed limit does not pace the native transfer.
- (void)setUploadsPaused:(BOOL)paused;

/// Destroys the SDK client, which commits its transfer cache before the app
/// exits.
- (void)shutdown;

/// Cancels that active download. It does nothing when none runs.
- (BOOL)cancelActiveDownloadOfNode:(uint64_t)handle;

/// MEGA's `retryPendingConnections`, so an extension request can nudge a
/// connection MEGA dropped while Kumo was idle (#15).
- (void)retryPendingConnectionsWithCompletion:
    (void (^)(KumoMegaFailure *_Nullable failure))completion;

/// The user agent of the current session, as MEGA's session list reports it.
- (void)currentSessionUserAgentWithCompletion:
    (void (^)(NSString *_Nullable userAgent, KumoMegaFailure *_Nullable failure))completion;

/// MEGA's session list, including this client's session.
- (void)sessionsWithCompletion:(void (^)(NSArray<KumoMegaSession *> *_Nullable sessions,
                                         KumoMegaFailure *_Nullable failure))completion;

- (void)logoutWithCompletion:(void (^)(KumoMegaFailure *_Nullable failure))completion;
@end

NS_ASSUME_NONNULL_END
