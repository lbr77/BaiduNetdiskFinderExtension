//
//  BDPEnginePrivate.h — internal dlopen/dlsym binder for libbrowserengine.dylib
//
//  The engine exports a plain-C ABI (browser_engine_*). Official client binds
//  it through koffi FFI in JS; here we resolve the same symbols directly.
//  Signatures below were verified against the official bindings in
//  core.asar/main.js (koffi .func declarations) — including the unintuitive
//  argument orders (cid BEFORE dirPath etc). Do not "fix" them.
//

#import <Foundation/Foundation.h>
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

// NOTE: deliberately no NS_ASSUME_NONNULL in this private header —
// nullability of the engine's C ABI is undocumented upstream.
typedef void (*BDPFetchFileListCallback)(const char *fileMeta, int32_t metaLen,
                                         int32_t pageCount, const char *errMsg,
                                         int32_t errLen, int32_t cookieIndex,
                                         int32_t errorNo, bool hasNext);
typedef void (*BDPGetTaskItemsCallback)(int32_t errorNo, int64_t cookie,
                                        const char *data, int32_t len);
typedef void (*BDPTaskEventCallback)(const char *json);
typedef void (*BDPCmdChangeCallback)(int32_t type);
typedef void (*BDPCmdErrorCallback)(const char *json, bool isUpload, int32_t type);
typedef void (*BDPExitFinishedCallback)(bool finished);

typedef void (*BDPInternalLogCallback)(uint32_t level, const char *msg);
typedef void (*BDPCommonEventCallback)(int32_t type, const char *data, int32_t len);

// ---- engine functions ----
typedef const char *(*BDPGetVersionFn)(void);
typedef uint32_t (*BDPGlobalInitFn)(BDPInternalLogCallback, BDPCommonEventCallback, const char *cmdline);
typedef uint32_t (*BDPGlobalUninitFn)(BDPExitFinishedCallback);
typedef uint32_t (*BDPElectronBeginUninitFn)(void);
typedef void     (*BDPFreeFn)(const char *);
typedef uint32_t (*BDPSetLoginStateFn)(const char *json);
typedef uint32_t (*BDPClearLoginStateFn)(void);
typedef uint32_t (*BDPSetConfigFn)(uint32_t option, const char *json);
typedef uint32_t (*BDPSetParamByIdFn)(int32_t paramId, const char *value);
typedef const char *(*BDPGetParamByIdFn)(int32_t paramId, int32_t *outLen);
typedef const char *(*BDPGetSettingFn)(bool encrypted, const char *section, const char *key, int32_t *outLen);
typedef uint32_t (*BDPSetSettingFn)(bool encrypted, const char *section, const char *key, const char *value);
typedef const char *(*BDPDecryptFn)(const char *input, int32_t *outLen);
typedef const char *(*BDPEncryptFn)(const char *input, int32_t *outLen);

typedef uint32_t (*BDPFetchFileListFn)(const char *cid, const char *dirPath,
                                       int32_t startIndex, int32_t pageCount,
                                       uint32_t sortType, bool isSortDesc,
                                       int64_t *outCookie, BDPFetchFileListCallback cb);
typedef uint32_t (*BDPSearchFileListFn)(const char *cid, const char *keyword,
                                        const char *extra, uint32_t dataSourceType,
                                        int32_t startIndex, int32_t pageCount,
                                        uint32_t sortType, bool isSortDesc,
                                        int64_t *outCookie, BDPFetchFileListCallback cb);
typedef uint32_t (*BDPRefreshCacheFn)(int32_t fileSpace, const char *cid);

typedef uint32_t (*BDPDownloadSelfFilesFn)(const char *cid, const char *jsonArray);
typedef uint32_t (*BDPSetTaskCallbackFn)(bool isUpload, BDPTaskEventCallback startCb,
                                         BDPTaskEventCallback progressCb,
                                         BDPTaskEventCallback endCb,
                                         BDPCmdChangeCallback cmdChangeCb,
                                         BDPCmdErrorCallback cmdErrorCb);
typedef uint32_t (*BDPGetTaskItemsFn)(const char *cid, bool isUpload, uint32_t type,
                                      int32_t startIndex, int32_t count,
                                      BDPGetTaskItemsCallback cb, int64_t *outCookie);
typedef uint32_t (*BDPPauseTaskFn)(const char *cid, bool isUpload, const char *taskIds);
typedef uint32_t (*BDPEnqueueTaskFn)(const char *cid, bool isUpload, const char *taskIds);
typedef uint32_t (*BDPDeleteTaskFn)(const char *cid, bool isUpload, const char *taskIds, bool deleteFile);

@interface BDPEngine : NSObject

@property (nonatomic, readonly) BOOL loaded;
@property (nonatomic, readonly, nullable) NSString *runtimeDirectory;

@property (nonatomic, nullable) BDPGetVersionFn getVersion;
@property (nonatomic, nullable) BDPGlobalInitFn globalInit;
@property (nonatomic, nullable) BDPGlobalUninitFn globalUninit;
@property (nonatomic, nullable) BDPElectronBeginUninitFn electronBeginUninit;
@property (nonatomic, nullable) BDPFreeFn freeStr;
@property (nonatomic, nullable) BDPSetLoginStateFn setLoginState;
@property (nonatomic, nullable) BDPClearLoginStateFn clearLoginState;
@property (nonatomic, nullable) BDPSetConfigFn setConfig;
@property (nonatomic, nullable) BDPSetParamByIdFn setParamById;
@property (nonatomic, nullable) BDPGetParamByIdFn getParamById;
@property (nonatomic, nullable) BDPGetSettingFn getSetting;
@property (nonatomic, nullable) BDPSetSettingFn setSetting;
@property (nonatomic, nullable) BDPDecryptFn decrypt;
@property (nonatomic, nullable) BDPEncryptFn encrypt;
@property (nonatomic, nullable) BDPFetchFileListFn fetchFileList;
@property (nonatomic, nullable) BDPSearchFileListFn searchFileList;
@property (nonatomic, nullable) BDPRefreshCacheFn refreshCache;
@property (nonatomic, nullable) BDPDownloadSelfFilesFn downloadSelfFiles;
@property (nonatomic, nullable) BDPSetTaskCallbackFn setTaskCallback;
@property (nonatomic, nullable) BDPGetTaskItemsFn getTaskItems;
@property (nonatomic, nullable) BDPPauseTaskFn pauseTask;
@property (nonatomic, nullable) BDPEnqueueTaskFn enqueueTask;
@property (nonatomic, nullable) BDPDeleteTaskFn deleteTask;

+ (instancetype)sharedEngine;

/// dlopen libbrowserengine.dylib from runtimeDirectory and resolve symbols.
/// Safe to call twice (no-op if loaded).
- (BOOL)loadFromRuntimeDirectory:(NSString *)runtimeDirectory error:(NSError **)error;

@end



#pragma clang diagnostic pop
