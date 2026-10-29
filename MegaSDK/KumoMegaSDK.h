#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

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
@end

@interface KumoMegaAccount : NSObject
@property (nonatomic, readonly) uint64_t userHandle;
@property (nonatomic, copy, readonly) NSString *email;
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

/// A MEGA error code with the SDK's text, or one of `KumoMegaClientCode`.
@interface KumoMegaFailure : NSObject
@property (nonatomic, readonly) NSInteger code;
@property (nonatomic, copy, readonly) NSString *message;
@end

/// One Account's MegaApi. Kumo constructs it here instead of through MEGA's
/// Objective-C bindings, so a later ticket can hand it a graphics processor
/// (ADR-0019). The user agent is `Kumo/<version> (macOS <version>)`.
@interface KumoMegaClient : NSObject

/// The user agent every MegaApi Kumo constructs sends: `Kumo/<version>
/// (macOS <version>)`. MEGA appends its own platform and MegaClient suffix.
+ (NSString *)userAgent;

/// The exact user agent this client sends, including MEGA's own suffix.
- (NSString *)clientUserAgent;

- (instancetype)initWithBasePath:(NSString *)basePath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// MEGA's `login`. The session string is the value for `resumeWithSession:`.
- (void)signInWithEmail:(NSString *)email
               password:(NSString *)password
             completion:(void (^)(NSString *_Nullable session,
                                  KumoMegaAccount *_Nullable account,
                                  KumoMegaFailure *_Nullable failure))completion;

/// MEGA's `fastLogin` with a session from `signInWithEmail:password:completion:`.
/// Returns the Account's user handle; MEGA's email arrives with `fetchNodes`.
- (void)resumeWithSession:(NSString *)session
               completion:(void (^)(uint64_t userHandle,
                                    KumoMegaFailure *_Nullable failure))completion;

/// MEGA's `fetchNodes`. `progress` receives the SDK's response counts.
- (void)fetchNodesWithProgress:(void (^)(KumoMegaFetchProgress *progress))progress
                    completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

- (void)rootNodeWithCompletion:(void (^)(KumoMegaNode *_Nullable node,
                                         KumoMegaFailure *_Nullable failure))completion;
- (void)childrenOfFolderWithHandle:(uint64_t)handle
                        completion:(void (^)(NSArray<KumoMegaNode *> *_Nullable children,
                                             KumoMegaFailure *_Nullable failure))completion;
- (void)nodeWithHandle:(uint64_t)handle
            completion:(void (^)(KumoMegaNode *_Nullable node,
                                 KumoMegaFailure *_Nullable failure))completion;
- (void)accountWithCompletion:(void (^)(KumoMegaAccount *_Nullable account,
                                        KumoMegaFailure *_Nullable failure))completion;

- (void)createFolderWithName:(NSString *)name
                      parent:(uint64_t)parentHandle
                  completion:(void (^)(KumoMegaNode *_Nullable folder,
                                       KumoMegaFailure *_Nullable failure))completion;

/// Deletes the node and its descendants for good, never to the Rubbish Bin.
- (void)removeNodeWithHandle:(uint64_t)handle
                  completion:(void (^)(KumoMegaFailure *_Nullable failure))completion;

/// The user agent of the current session, as MEGA's session list reports it.
- (void)currentSessionUserAgentWithCompletion:(void (^)(NSString *_Nullable userAgent,
                                                        KumoMegaFailure *_Nullable failure))completion;

/// MEGA's session list, including this client's session.
- (void)sessionsWithCompletion:(void (^)(NSArray<KumoMegaSession *> *_Nullable sessions,
                                         KumoMegaFailure *_Nullable failure))completion;

- (void)logoutWithCompletion:(void (^)(KumoMegaFailure *_Nullable failure))completion;
@end

NS_ASSUME_NONNULL_END
