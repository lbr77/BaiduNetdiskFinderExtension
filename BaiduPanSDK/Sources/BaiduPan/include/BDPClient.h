//
//  BDPClient.h
//  BaiduPan — XCFramework wrapper over BaiduNetdisk libbrowserengine.dylib
//
//  One process = one client (the engine is a monolithic singleton; do NOT
//  create several). Typical lifecycle:
//
//    BDPClient *client = [BDPClient sharedClient];
//    [client initializeEngineWithRuntimeDirectory:runtimeDir completion:...];
//    [client setLoginState:state completion:...];
//    [client listDirectory:@"/" ...];
//    [client enqueueDownloads:@[req] completion:...];
//    ...
//    [client shutdownEngine];  // REQUIRED before process exit, engine thread
//                              // teardown crashes with libc++abi otherwise.
//

#import <Foundation/Foundation.h>
#import <BaiduPan/BDPModels.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^BDPErrorCompletion)(NSError * _Nullable error);
typedef void (^BDPFileItemCompletion)(BDPFileItem * _Nullable item, NSError * _Nullable error);
typedef void (^BDPFileListCompletion)(NSArray<BDPFileItem *> * _Nullable items,
                                      BOOL hasNext,
                                      NSError * _Nullable error);
typedef void (^BDPTaskListCompletion)(NSArray<BDPTaskItem *> * _Nullable tasks,
                                      NSError * _Nullable error);
typedef void (^BDPQuotaCompletion)(long long totalBytes, long long usedBytes,
                                   NSError * _Nullable error);
typedef void (^BDPStringCompletion)(NSString * _Nullable value, NSError * _Nullable error);

@protocol BDPDownloadDelegate <NSObject>
@optional
/// All callbacks arrive on a private serial queue, never the engine thread.
- (void)downloadTaskDidStart:(BDPTaskItem *)task;
- (void)downloadTaskDidProgress:(BDPTaskItem *)task;
- (void)downloadTaskDidEnd:(BDPTaskItem *)task;
/// Raw engine JSON (stringly typed) for fields the wrapper doesn't parse yet.
- (void)downloadEventRawJSON:(NSString *)json phase:(NSString *)phase;
@end

@interface BDPClient : NSObject

+ (instancetype)sharedClient;

@property (nonatomic, readonly) BOOL engineInitialized;
@property (nonatomic, readonly) BOOL loggedIn;
@property (nonatomic, readonly, nullable) BDPLoginState *loginState;
@property (nonatomic, weak, nullable) id<BDPDownloadDelegate> downloadDelegate;

#pragma mark - Engine lifecycle

/// dlopen() libbrowserengine.dylib located in `runtimeDirectory` and call
/// browser_engine_global_init(). `runtimeDirectory` must contain the flat set:
///   libbrowserengine.dylib libdls.dylib libkernel.dylib libbnusdk.dylib
///   libbtsdk.dylib libnetbase.dylib libminosagent.dylib libsyncengine.dylib
///   libentsyncengine.dylib libsecsdk.dylib netdisk_service baidunetdiskhost
/// (all other engine dylibs are resolved dladdr-relative to libbrowserengine,
///  and helper executables the same way — flat layout is mandatory.)
///
/// @param dataDirectory where the engine keeps its sqlite caches/settings.
///        Pass nil to reuse the official client's store
///        (~/Library/Application Support/com.baidu.BaiduNetdisk-mac) — handy
///        for credential reuse, but dangerous if both apps run: the engines
///        share sqlite WAL files. Prefer an isolated directory in production.
- (void)initializeEngineWithRuntimeDirectory:(NSString *)runtimeDirectory
                              dataDirectory:(nullable NSString *)dataDirectory
                                 completion:(BDPErrorCompletion)completion;

/// Convenience for passing BaiduPanRuntime.bundle directly (uses its Contents/Frameworks).
- (void)initializeEngineWithRuntimeBundle:(NSBundle *)bundle
                            dataDirectory:(nullable NSString *)dataDirectory
                               completion:(BDPErrorCompletion)completion;

/// Graceful engine teardown. MUST be called before process exit; the engine's
/// thread teardown crashes the process (libc++abi) otherwise. After shutdown
/// the client cannot be re-initialized in the same process (engine limitation).
- (void)shutdownEngine;

#pragma mark - Login

/// Push login state into the engine. Required before any file op/download.
- (void)setLoginState:(BDPLoginState *)state completion:(BDPErrorCompletion)completion;

/// Convenience: pull the official client's own persisted credentials from its
/// encrypted store (get_setting + decrypt). Requires the official client to
/// be (or have been) logged in on this machine and `dataDirectory` of init to
/// point at the same store (i.e. nil default). Produces a ready-to-use
/// BDPLoginState including the server-issued sign_key.
- (void)loadLoginStateFromOfficialStoreWithCompletion:
    (void (^)(BDPLoginState * _Nullable state, NSError * _Nullable error))completion;

/// Independent of engine: exchange cookies for a fresh sign_key against
/// pan.baidu.com/api/report/user using pc_uniyunguanjia_login.
- (void)fetchSignKeyWithBDUSS:(NSString *)bduss
                       stoken:(NSString *)stoken
                   completion:(void (^)(NSString * _Nullable signKey,
                                        NSDictionary * _Nullable userInfo,
                                        NSError * _Nullable error))completion;

/// Independent of engine: given BDUSS + STOKEN obtained from a WKWebView login
/// at passport.baidu.com, queries loginStatus + report/user and constructs a
/// complete BDPLoginState ready for -setLoginState:completion:.
- (void)loginStateFromWebCookiesWithBDUSS:(NSString *)bduss
                                   stoken:(NSString *)stoken
                               passStoken:(nullable NSString *)passStoken
                               completion:(void (^)(BDPLoginState * _Nullable state,
                                                    NSError * _Nullable error))completion;

- (void)clearLoginStateWithCompletion:(BDPErrorCompletion)completion;

#pragma mark - File operations

/// engine-backed listing. NOTE the engine takes cid BEFORE dirPath — the
/// wrapper hides that footgun. cid "0" = personal netdisk.
- (void)listDirectory:(NSString *)path
                  cid:(NSString *)cid
           startIndex:(NSInteger)startIndex
            pageCount:(NSInteger)pageCount
             sortType:(NSInteger)sortType   // 0 name 1 size 2 mtime 3 type
            isSortDesc:(BOOL)isSortDesc
           completion:(BDPFileListCompletion)completion;

/// Refresh server-backed list cache after mutations; needed for listDirectory
/// to observe create/delete/move done through REST APIs.
- (void)refreshCacheForCID:(NSString *)cid completion:(BDPErrorCompletion)completion;

/// Full-text-ish server search within netdisk.
- (void)searchFilesWithKeyword:(NSString *)keyword
                           dir:(NSString *)dir
                           cid:(NSString *)cid
                    startIndex:(NSInteger)startIndex
                     pageCount:(NSInteger)pageCount
                      sortType:(NSInteger)sortType
                     isSortDesc:(BOOL)isSortDesc
                    completion:(BDPFileListCompletion)completion;

// -- REST operations (mirrors official client's /api/* usage, cookie-auth) --

- (void)createDirectory:(NSString *)path completion:(BDPErrorCompletion)completion;
- (void)createDirectoryAtPath:(NSString *)path completion:(BDPFileItemCompletion)completion;
/// filemanager opera=delete/move/copy/rename. Paths are server paths.
- (void)deleteFilesAtPaths:(NSArray<NSString *> *)paths completion:(BDPErrorCompletion)completion;
- (void)moveFilesAtPaths:(NSArray<NSString *> *)paths
             toDirectory:(NSString *)destDir
              completion:(BDPErrorCompletion)completion;
- (void)copyFilesAtPaths:(NSArray<NSString *> *)paths
             toDirectory:(NSString *)destDir
              completion:(BDPErrorCompletion)completion;
- (void)renameFileAtPath:(NSString *)path
                 newName:(NSString *)newName
              completion:(BDPErrorCompletion)completion;

/// Upload a local file to `remoteDirectory` via PCS precreate -> superfile2 -> create.
/// Returns the created BDPFileItem (with fsId, md5, mtime, size).
- (void)uploadFileAtURL:(NSURL *)fileURL
            toDirectory:(NSString *)remoteDirectory
               filename:(nullable NSString *)filename
               progress:(nullable void (^)(double fraction))progress
             completion:(BDPFileItemCompletion)completion;

/// Fetch HLS M3U8 playlist text for streaming a video without downloading it.
/// `quality`: @"M3U8_AUTO_1080", @"M3U8_AUTO_720", @"M3U8_AUTO_480", @"M3U8_AUTO_360".
/// Automatically handles both SVIP (single request) and normal users (two-step adToken).
- (void)fetchStreamingM3U8ForPath:(NSString *)serverPath
                          quality:(NSString *)quality
                       completion:(BDPStringCompletion)completion;

#pragma mark - Download

/// Enqueue downloads; engine spawns/maintains its own pipeline (in-process
/// btsdk + out-of-process baidunetdiskhost P2P plugin host via Mojo).
/// Returns immediately; progress arrives through downloadDelegate.
- (void)enqueueDownloads:(NSArray<BDPDownloadRequest *> *)requests
                     cid:(NSString *)cid
              completion:(BDPErrorCompletion)completion;

- (void)pauseTaskWithID:(NSString *)taskId completion:(BDPErrorCompletion)completion;
- (void)resumeTaskWithID:(NSString *)taskId completion:(BDPErrorCompletion)completion;
- (void)deleteTaskWithID:(NSString *)taskId deleteFile:(BOOL)deleteFile completion:(BDPErrorCompletion)completion;

/// Snapshot of transfer list. `type`: 0 all, per FileDownloadCmdType.
- (void)fetchTaskItemsForCID:(NSString *)cid
                    isUpload:(BOOL)isUpload
                        type:(NSInteger)type
                  startIndex:(NSInteger)startIndex
                   pageCount:(NSInteger)pageCount
                  completion:(BDPTaskListCompletion)completion;

#pragma mark - Misc

/// total/used bytes, from engine quota events (available after login).
- (void)fetchQuotaWithCompletion:(BDPQuotaCompletion)completion;

/// engine version string, e.g. "1.3.7.35".
@property (nonatomic, readonly, nullable) NSString *engineVersion;

@end

NS_ASSUME_NONNULL_END
