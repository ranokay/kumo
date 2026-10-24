# MEGA SDK resume, change tracking and several Accounts

Checked on 2026-10-15 against `github.com/meganz/sdk` master at commit `7e4519cc1d8c42312444482766b761c899894e6f` (committed 2026-10-12, 182 commits after the v10.21.0 tag Kumo pins). Every `path:line` below refers to that commit. Statements marked "Inference" are conclusions drawn from the code, not things the SDK documents or does in one place.

## Short answer

- `fastLogin` with an existing cache is not an offline operation. The SDK sends a login command and then a `ug` user-data command before `fetchNodes` reports success. Only then does it reopen the server-client channel at the cached sequence number and replay what changed while the app was away.
- The SDK doesn't hold the whole node tree in memory. On resume the SDK loads the root nodes and their direct children from SQLite, and loads every other node on first access. Loaded nodes stay in an LRU cache whose default size is unlimited. The SDK documents no per-node memory figure or startup time.
- The sequence number (`scsn`) is an opaque marker that changes in step with each committed batch of changes. The header says it cannot be compared. The SDK has no call that returns "changes since sequence number X", so it cannot back a File Provider sync anchor by itself.
- `catchup` completes only when the server reports no further pending action packets for the request it forced. It has no timeout and no failure path.
- Several `MegaApi` instances can run in one process. Each has its own thread, HTTP stack and SQLite file under its own `basePath`. Logging, libcurl initialisation and a few constants are process-wide. MEGA's own integration tests run two accounts this way.

## Resuming from the local cache

### What `basePath` holds

`MegaApiImpl::init` creates a `MegaDbAccess` rooted at `basePath`, or at the current working directory when `basePath` is null (`src/megaapi_impl.cpp:7357-7366`). The SQLite file is named `megaclient_statecache<version>_<name>.db` (`src/db/sqlite.cpp:52-70`). For an account, `<name>` is derived from the session ID (`src/megaclient.cpp:12766-12782`), so the cache can only be resumed with the same session string. The class comment says the persistent node cache "will only be loaded by logging in with a session key", and asks the app to save `dumpSession` output for that reason (`include/megaapi.h:12043-12049`).

The SDK opens the file in SQLite's serialized threading mode and switches it to WAL journalling on non-iOS targets (`src/db/sqlite.cpp:388-410`). It keeps a transaction open at all times and commits only when it holds an up-to-date sequence number (`src/megaclient.cpp:12829-12831`).

### What `fastLogin` does

`MegaClient::login(string session)` parses the session, calls `checkForResumeableSCDatabase()` to open the SQLite file and read the cached sequence number, and then queues a `CommandLogin` to the server (`src/megaclient.cpp:12468-12500`, `12291-12299`). Login therefore needs a server round trip even when a cache exists.

When the client-server request fails for connectivity reasons, the SDK backs off and resends the same request later rather than failing it (`src/megaclient.cpp:2321-2325`, comment "the in-progress request will be resent, unchanged (for idempotence), when ready again").

### What `fetchNodes` does with a cache

`MegaClient::fetchnodes` opens the table and truncates it if no cached sequence number exists (`src/megaclient.cpp:16455-16461`). If the account is logged in, the node manager is not yet ready and a cached sequence number exists, it calls `fetchsc` (`src/megaclient.cpp:16465-16469`).

`fetchsc` reads the `statecache` table: the cached sequence number, users, pending contact requests, user alerts, chats, sets and the stored sequence tag (`src/megaclient.cpp:15631-15829`). It then calls `NodeManager::loadNodes` (`src/megaclient.cpp:15807`), which loads only the root nodes (Cloud Drive, Vault, Rubbish Bin) and their first-level children (`src/nodemanager.cpp:1930-1950`).

After `fetchsc`, the SDK sends `getuserdata` (`ug`) to the server (`src/megaclient.cpp:16573`). Only when that completes does it set the sequence number to the cached value, mark the state as not current, and report `fetchnodes_result(API_OK)` (`src/megaclient.cpp:16490-16535`). If `ug` fails, `fetchNodes` fails with `API_EINTERNAL` (`src/megaclient.cpp:16553-16558`).

From there the server-client channel requests action packets from the cached sequence number onward. The account is fully up to date only when `EVENT_NODES_CURRENT` fires (`include/megaapi.h:6804-6805`, fired at `src/megaclient.cpp:5794`).

Inference: a cold start with no network cannot finish `fastLogin` plus `fetchNodes`, so the SDK cannot answer File Provider enumeration from its cache while offline at launch. Kumo needs its own item store if Finder should list a Drive before the network is back.

### Load cost and memory

Since the "nodes on demand" rework, `NodeManager` hides whether a node is in RAM. If it is not, it loads it from the `nodes` table (`include/mega/nodemanager.h:407-417`). Its map holds "nodes that have been loaded in RAM from DB (not necessarily all of them)" (`include/mega/nodemanager.h:739-740`). `getNodeByHandle` and `getChildren` fall back to the database (`include/mega/nodemanager.h:441-445`). For folders with more than 3000 children, child lookups go to the database instead of scanning RAM (`include/mega/nodemanager.h:742-743`).

A first fetch from the server keeps in RAM only root nodes, first-level Cloud Drive children and nodes arriving through action packets. It writes every other node to the database and keeps only a small index entry for it (`src/nodemanager.cpp:312-355`).

Every node that is loaded goes into an LRU list. The default maximum is `UINT64_MAX` (`include/mega/nodemanager.h:745`, and `include/megaapi.h:20007-20013` says "By default it's defined at unsigned long long max value"). Eviction only runs when the list exceeds that maximum (`src/nodemanager.cpp:2233-2258`). Inference: with defaults, every node the app touches stays in memory for the life of the process. An enumeration that walks the whole tree pulls the whole tree into RAM. `MegaApi::setLRUCacheSize` caps it (`include/megaapi.h:20007-20020`). A loaded node holds a strong reference to its parent (`include/mega/node.h:410`), so a cached node keeps its ancestors loaded. The index entry holds only a weak reference (`include/mega/node.h:156`), so an evicted node is freed once nothing else references it.

The SDK times each load phase (`fnstats.timeToCached`, `timeToCurrent`, and so on), but sends these timings to MEGA as event 99426 (`src/megaclient.cpp:5816`) instead of exposing them through the public API. `getNumNodes` and `getAccurateNumNodes` return the node count (`include/megaapi.h:19987-20004`). I found no documented memory-per-node or startup-time figure in the SDK. Those numbers need a measurement spike.

The Objective-C wrapper does not expose `setLRUCacheSize`, `getNumNodesAtCacheLRU` or `getSequenceTag`: none of these names appear in `bindings/ios/include/`. Kumo would need a small Objective-C++ shim to reach them.

## Change markers

### Sequence number

`getSequenceNumber` "indicates the state of a MEGA account known by the SDK. When external changes are received via actionpackets, the sequence number is updated and changes are commited to the local cache" (`include/megaapi.h:13488-13498`). It returns `client->scsn.text()` (`src/megaapi_impl.cpp:8172-8176`), which is the base64 text of an 8-byte value sent by the server (`include/mega/megaclient.h:216-240`, `src/megaclient.cpp:1379-1400`). The `getSequenceTag` doc says "Contrary to sequence numbers, sequence tags can be compared" (`include/megaapi.h:13506`). So the sequence number tells you whether the state changed, but not which of two states is newer.

`EVENT_COMMIT_DB` carries the sequence number in `getText()` each time the SDK commits (`include/megaapi.h:6788-6789`, `src/megaapi_impl.cpp:16486-16491`). The Objective-C docs say this event "can be used to keep synchronization between the SDK cache and the cache managed by the app thanks to the sequence number" (`bindings/ios/include/MEGAGlobalDelegate.h:135-139`). The wrapper exposes `sequenceNumber` (`bindings/ios/include/MEGASdk.h:1322`).

No public call takes a sequence number and returns the changes since then. The search for "sequence number" in `include/megaapi.h` finds only the getter and the event. Inference: Kumo cannot give the SDK an old anchor and get a delta back. A File Provider anchor has to index Kumo's own change journal, filled from `onNodesUpdate`. Kumo can store the sequence number next to each journal entry to detect that the SDK cache moved on without it.

### Sequence tag

`getSequenceTag` returns a comparable marker that covers only "external changes occurred in v3 enabled clients" (`include/megaapi.h:13501-13513`). The SDK compares tags by length, then lexicographically (`src/megaclient.cpp:6878-6880`). `MegaGlobalListener::onSeqTagUpdate` is documented as "Subject to significatnt alterations in future as this is based on internal implementation details" (`include/megaapi.h:10094-10102`). Kumo should not build on it.

### Ordering of notification and commit

When a batch of action packets ends with its `sn` field, `sc_storeSn` stores the new sequence number and calls `sc_purgeAndCommit` (`src/megaclient.cpp:5705-5725`). That runs `notifypurge`, which writes the sequence number and changed records into the open transaction (`src/megaclient.cpp:9183-9210`). It then delivers `onNodesUpdate` (`src/megaclient.cpp:9215`, `src/nodemanager.cpp:1810-1830`), and only after that commits SQLite and fires `EVENT_COMMIT_DB`. `fireOnNodesUpdate` calls each listener synchronously on the SDK thread (`src/megaapi_impl.cpp:18897-18909`).

Inference: if Kumo writes its journal inside `onNodesUpdate` on the SDK thread, the journal entry is durable before the SDK commits the new sequence number. If the process dies between the two, the SDK replays the batch from the old sequence number on the next start, so the journal must tolerate duplicates.

The Objective-C wrapper changes this. `addMEGAGlobalDelegate:` registers on `ListenerQueueTypeMain` (`bindings/ios/MEGASdk.mm:304-306`), and the wrapper copies the node list and dispatches it asynchronously (`bindings/ios/Private/DelegateMEGAGlobalListener.mm:71-83`, `bindings/ios/ListenerDispatch.mm:24-41`). To keep the ordering above, Kumo should register with `ListenerQueueTypeCurrent` (`bindings/ios/include/ListenerDispatch.h:28`, `bindings/ios/include/MEGASdk.h:665`).

### The `NULL` node list

`onNodesUpdate` receives `NULL` "when the full account is reloaded or a large number of server notifications arrives at once" (`include/megaapi.h:10022-10035`). The SDK also passes `NULL` once at the end of every `fetchNodes`, including a cache resume, right after `EVENT_NODES_CURRENT` (`src/megaclient.cpp:5794-5818`). During a fetch from the server, per-node notifications are suppressed (`src/nodemanager.cpp:1825`), so after a reload the app gets no per-node delta at all.

Inference: Kumo has to treat `NULL` as "rescan or expire the anchor" unless it can tell it apart from the routine end-of-resume call. After a cache resume, the per-node callbacks for the catch-up batches have already arrived before that `NULL`. After `EVENT_RELOADING`, they have not.

## `catchup`

The doc says that when `catchup` finishes with `API_OK`, "the SDK is guaranteed to be up to date (as for the time this function is called)" (`include/megaapi.h:24386-24395`, wrapped as `catchupWithDelegate:` at `bindings/ios/include/MEGASdk.h:9264-9274`).

The implementation queues the request (`src/megaapi_impl.cpp:12637-12642`). `MegaClient::catchup` then drops the in-flight long-poll and resets the channel's backoff (`src/megaclient.cpp:5177-5188`). The next request goes to `sc/wsc?sn=<scsn>` instead of the wait URL (`src/megaclient.cpp:3438-3459`). The request completes when a response arrives without `"ir":1`, meaning no more batches are queued (`src/megaclient.cpp:5859-5867`). `catchup_result` always finishes with `API_OK` (`src/megaapi_impl.cpp:17831-17838`).

Inference: `catchup` has no timeout and no error path. Offline, or before `fetchNodes` has set a sequence number (the channel waits for `scsn.ready()`, `src/megaclient.cpp:3415`), it stays pending. Kumo should not await it without its own timeout.

## The server-client channel, suspension and offline

Each `MegaApi` keeps one long-poll HTTP request open for action packets. It posts to the URL the server last sent in the `w` field, or to `<APIURL>wsc`, with `?sn=<scsn>&isn=1&h=1` (`src/megaclient.cpp:3415-3475`, `5649-5651`). The response carries an `a` array of action packets, `ir` when more batches follow, and `sn` with the new sequence number (`src/megaclient.cpp:5631-5700`).

Before the response starts, the server sends HTTP 103 heartbeats about every 10 seconds. If none arrives within `HEARTBEATTIMEOUT` (200 deciseconds), the SDK reconnects with backoff. Once the response has started, `SCREQUESTTIMEOUT` (400 deciseconds) applies (`src/megaclient.cpp:26301-26330`, `src/http.cpp:46-55`). Failed requests back off exponentially. The base doubles up to 6000 deciseconds (10 minutes) and gets up to 50% random jitter (`src/megaclient.cpp:26282-26299`, `src/backofftimer.cpp:44-57`).

`retryPendingConnections` re-arms the channel when no request is in flight (`src/megaclient.cpp:4230-4233`). Its doc recommends calling it "on every user interaction" (`include/megaapi.h:12752-12781`). `catchup` also resets the backoff.

Server error replies on the channel (`src/megaclient.cpp:26168-26223`):

- `API_ESID` stops the channel, because the session is no longer valid.
- `API_ETOOMANY` logs "Too many pending updates - reloading local state". The SDK stops the channel, fires `EVENT_RELOADING` (`include/megaapi.h:6836-6837`), and runs `fetchnodes` with `nocache` and `forceLoadFromServers` set, which is a full download of the tree.
- `API_EAGAIN` and `API_ERATELIMIT` lead to a retry with backoff.

After a suspension or an offline period, the SDK resumes from the sequence number it holds in RAM, or from SQLite after a restart. The server replays the missed action packets, possibly over several batches. The other outcome is `API_ETOOMANY` and a full reload. The cut-off for `API_ETOOMANY` lives on the server, not in the SDK.

`megaapi.h` has no suspend or background API; searching it for "suspend" and "background" finds only account-suspension texts. SDK timers run on `std::chrono::steady_clock` (`src/utils.cpp:1962-1969`). Whether that clock counts time the Mac spends asleep is a libc++ detail I did not verify. Inference: after a wake or a network change, Kumo should call `catchup` or `retryPendingConnections` instead of waiting for the heartbeat timeout or a backoff of up to 15 minutes.

## Several `MegaApi` instances in one process

`MegaApiImpl::init` gives each instance its own resources (`src/megaapi_impl.cpp:7313-7398`):

- a `MegaHttpIO` (`src/megaapi_impl.cpp:7352`), which is a `CurlHttpIO` (`include/megaapi_impl.h:105-112`) with its own libcurl multi handles for API, download and upload traffic (`src/posix/net.cpp:385-387`). Connections are therefore not shared between instances.
- a waiter and file system access objects.
- a `MegaDbAccess` rooted at that instance's `basePath` (`src/megaapi_impl.cpp:7366`).
- a `MegaClient` with a worker queue of `workerThreadCount` threads, default 1 (`include/megaapi.h:12444-12449`, `src/megaclient.cpp:2005`).
- a dedicated SDK thread (`src/megaapi_impl.cpp:7395-7396`).
- a graphics processing thread, when a graphics provider is passed (`src/megaapi_impl.cpp:7368-7372`).

`Package.swift` does not define `ENABLE_SYNC` (`Package.swift:46-58`), so the Swift package builds no sync engine and no sync thread.

Process-wide state:

- libcurl global init and cleanup, reference-counted under a static mutex (`src/posix/net.cpp:173`, `347-383`, `598-609`).
- logging. `setLogLevel` and `addLoggerObject` are static (`include/megaapi.h:14447`, `14575`). `setLoggingName` exists because "multiple MegaApi instances are used in a single application" (`include/megaapi.h:14615-14625`).
- the decisecond clock `Waiter::ds` (`src/waiterbase.cpp:27-35`).
- the website URL `MegaClient::MEGAURL`, guarded by a static shared mutex (`include/mega/megaclient.h:1972-1973`).

MEGA's integration tests run several instances in one process, each logged into a different test account with its own cache folder `sdk_test_mega_cache_<index>` (`tests/integration/SdkTest_test.cpp:140-160`, `2399`, `2505-2509`; for example `getAccountsForTest(2)` at line 1164).

The Objective-C initializer `initWithAppKey:userAgent:basePath:` creates a new `MegaApi` for each `MEGASdk` object (`bindings/ios/MEGASdk.mm:235-243`). `MegaApi` can also log out and log in to another account serially (`include/megaapi.h:12054`). `localLogout` ends the local session without invalidating it on the server, while `logout` invalidates it (`include/megaapi.h:17690-17725`).

Inference: one `MegaApi` per Account, each with its own `basePath`, matches how MEGA tests the SDK. Each Account adds at least two threads, its own sockets and its own SQLite file. Separate `basePath` folders also let Kumo delete one Account's cache without touching the others.

## Side finding

`Package.swift` gets the native dependencies (`libcryptopp`, `libcurl`, `libsodium`, `libuv` and the rest) as prebuilt `.xcframework` binary targets downloaded from MEGA's S3 bucket, pinned by checksum (`Package.swift:90-119`). This answers the open question in `docs/research/mega-sdk.md` about how the package obtains them.

## Open questions

- What are the real startup time, from `fastLogin` to `EVENT_NODES_CURRENT`, and the resident memory for a large account, with and without `setLRUCacheSize`? This needs a spike with a test account.
- How long can a session stay offline before the server answers `API_ETOOMANY` and forces a full reload?
- Does macOS run one File Provider extension process per domain, or one for all of Kumo's domains? That decides whether several `MegaApi` instances ever share a process.
- Can the menu-bar app and the extension safely open the same `basePath`, or does each process need its own session and cache? The SDK appears to assume one `MegaClient` per SQLite file (inference).
- Does `std::chrono::steady_clock` on macOS count time asleep? This affects how fast the channel reconnects after wake without an explicit `catchup`.
- Which account changes carry a sequence tag ("v3 enabled clients"), and could the tag ever replace the sequence number as an orderable marker?
