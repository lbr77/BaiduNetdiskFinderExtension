//
//  BDPClient.m
//
//  Threading model: engine invokes callbacks on ITS OWN threads. Every block
//  we hand out is copied onto a private serial queue (bdp.client.callbacks).
//  Cookie-indexed completions are stashed in NSMutableDictionaries guarded
//  by an unfair lock — the engine correlates async results purely by the
//  cookie echoed back in the callback.
//
//  Static trampolines are required because the engine stores plain C function
//  pointers for its lifetime. They reach internal state through private CLASS
//  methods (never instance ivars — illegal from file-scope C functions).
//

#import "BDPClient.h"
#import "BDPEnginePrivate.h"
#import <CommonCrypto/CommonDigest.h>
#import <os/lock.h>

// internal class method used by the trampolines before its definition below
@interface BDPClient (BDPInternal)
+ (NSArray<BDPTaskItem *> *)parseTaskRows:(NSArray *)rows;
@end

@interface BDPClient ()
@property (nonatomic, readwrite) BDPLoginState *loginState;
@end

// Private class-level shared state. One process = one client anyway.
static os_unfair_lock BDPStateLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, id> *BDPPendingList;   // int32 cookieIndex -> BDPFileListCompletion
static NSMutableDictionary<NSNumber *, id> *BDPPendingTasks;  // int64 cookie      -> BDPTaskListCompletion
static dispatch_queue_t BDPCallbackQueue;
static BOOL BDPQuotaValid;
static long long BDPQuotaTotal, BDPQuotaUsed;

static void BDPInitSharedState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        BDPPendingList = [NSMutableDictionary dictionary];
        BDPPendingTasks = [NSMutableDictionary dictionary];
        BDPCallbackQueue = dispatch_queue_create("bdp.client.callbacks", DISPATCH_QUEUE_SERIAL);
    });
}

#pragma mark - static trampolines

static void BDPLogTrampoline(uint32_t level, const char *msg) {
    if (level >= 48 && msg) NSLog(@"[bdengine %u] %s", level, msg);
}

static void BDPCommonEventTrampoline(int32_t type, const char *data, int32_t len) {
    if (type != 84 || !data) return; // quota update only, for now
    NSData *d = [NSData dataWithBytes:data length:strlen(data)];
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class]) return;
    os_unfair_lock_lock(&BDPStateLock);
    BDPQuotaValid = YES;
    BDPQuotaTotal = [json[@"total_space"] longLongValue];
    BDPQuotaUsed  = [json[@"used_space"] longLongValue];
    os_unfair_lock_unlock(&BDPStateLock);
}

static void BDPFileListTrampoline(const char *fileMeta, int32_t metaLen,
                                  int32_t pageCount, const char *errMsg,
                                  int32_t errLen, int32_t cookieIndex,
                                  int32_t errorNo, bool hasNext) {
    os_unfair_lock_lock(&BDPStateLock);
    BDPFileListCompletion completion = BDPPendingList[@(cookieIndex)];
    [BDPPendingList removeObjectForKey:@(cookieIndex)];
    os_unfair_lock_unlock(&BDPStateLock);
    if (!completion) return;

    // Copy everything off the engine thread NOW; pointers are engine-owned.
    NSString *meta = fileMeta ? @(fileMeta) : nil;
    NSString *err = errMsg ? @(errMsg) : nil;

    dispatch_async(BDPCallbackQueue, ^{
        if (errorNo != 0) {
            NSString *msg = err.length ? err : [NSString stringWithFormat:@"engine filelist error %d", errorNo];
            completion(nil, hasNext, [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                userInfo:@{NSLocalizedDescriptionKey: msg,
                           @"errno": @(errorNo)}]);
            return;
        }
        NSArray *rows = nil;
        if (meta) {
            rows = [NSJSONSerialization JSONObjectWithData:[meta dataUsingEncoding:NSUTF8StringEncoding]
                                                   options:0 error:nil];
        }
        NSMutableArray<BDPFileItem *> *items = [NSMutableArray array];
        if ([rows isKindOfClass:NSArray.class]) {
            for (NSDictionary *row in rows) {
                BDPFileItem *item = [BDPFileItem itemWithEngineJSON:row];
                if (item) [items addObject:item];
            }
        }
        completion(items, hasNext, nil);
    });
}

static void BDPTaskItemsTrampoline(int32_t errorNo, int64_t cookie, const char *data, int32_t len) {
    os_unfair_lock_lock(&BDPStateLock);
    BDPTaskListCompletion completion = BDPPendingTasks[@(cookie)];
    [BDPPendingTasks removeObjectForKey:@(cookie)];
    os_unfair_lock_unlock(&BDPStateLock);
    if (!completion) return;

    NSString *payload = data ? [[NSString alloc] initWithBytes:data length:(len > 0 ? len : strlen(data)) encoding:NSUTF8StringEncoding] : nil;

    dispatch_async(BDPCallbackQueue, ^{
        if (errorNo != 0) {
            completion(nil, [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                userInfo:@{NSLocalizedDescriptionKey: @"get_task_items failed", @"errno": @(errorNo)}]);
            return;
        }
        NSArray *rows = payload ? [NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding]
                                                                 options:0 error:nil] : nil;
        completion([BDPClient parseTaskRows:rows], nil);
    });
}

// task event trampolines — need BDPDownloadDelegate from the live instance
static void BDPDispatchTaskEvent(const char *json, NSString *phase) {
    BDPClient *client = [BDPClient sharedClient];
    id<BDPDownloadDelegate> delegate = client.downloadDelegate;
    if (!delegate) return;
    NSString *raw = json ? @(json) : @"";
    BDPTaskItem *item = nil;
    if (json) {
        NSData *d = [NSData dataWithBytes:json length:strlen(json)];
        NSDictionary *row = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([row isKindOfClass:NSDictionary.class]) {
            item = [BDPClient parseTaskRows:@[row]].firstObject;
        }
    }
    dispatch_async(BDPCallbackQueue, ^{
        if ([phase isEqualToString:@"start"] && item &&
            [delegate respondsToSelector:@selector(downloadTaskDidStart:)]) {
            [delegate downloadTaskDidStart:item];
        } else if ([phase isEqualToString:@"progress"] && item &&
                   [delegate respondsToSelector:@selector(downloadTaskDidProgress:)]) {
            [delegate downloadTaskDidProgress:item];
        } else if ([phase isEqualToString:@"end"] && item &&
                   [delegate respondsToSelector:@selector(downloadTaskDidEnd:)]) {
            [delegate downloadTaskDidEnd:item];
        }
        if ([delegate respondsToSelector:@selector(downloadEventRawJSON:phase:)]) {
            [delegate downloadEventRawJSON:raw phase:phase];
        }
    });
}

static void BDPTaskEventStartTrampoline(const char *json)    { BDPDispatchTaskEvent(json, @"start"); }
static void BDPTaskEventProgressTrampoline(const char *json) { BDPDispatchTaskEvent(json, @"progress"); }
static void BDPTaskEventEndTrampoline(const char *json)      { BDPDispatchTaskEvent(json, @"end"); }
static void BDPCmdChangeTrampoline(int32_t type) { /* queue-level events not surfaced yet */ }
static void BDPCmdErrorTrampoline(const char *json, bool isUpload, int32_t type) {
    if (json) NSLog(@"[bdengine] task error (upload=%d type=%d): %s", isUpload, type, json);
}
static void BDPExitFinishedTrampoline(bool finished) {
    NSLog(@"[bdengine] exit finished=%d", finished);
}

#pragma mark - BDPClient

@implementation BDPClient {
    BOOL _engineInitialized;
    BOOL _shutdown;
    NSString *_dataDirectory;
}

+ (instancetype)sharedClient {
    static BDPClient *client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        BDPInitSharedState();
        client = [[BDPClient alloc] init];
    });
    return client;
}

- (BOOL)engineInitialized { return _engineInitialized; }
- (BOOL)loggedIn { return self.loginState != nil; }

+ (NSArray<BDPTaskItem *> *)parseTaskRows:(NSArray *)rows {
    NSMutableArray<BDPTaskItem *> *out = [NSMutableArray array];
    if (![rows isKindOfClass:NSArray.class]) return out;
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:NSDictionary.class]) continue;
        BDPTaskItem *t = [[BDPTaskItem alloc] init];
        // engine keys are stringly-typed and have shifted across versions;
        // probe known variants, keep raw for everything else.
        t.taskId     = row[@"task_id"] ?: row[@"taskId"] ?: row[@"id"] ?: @"";
        t.serverPath = row[@"server_path"] ?: row[@"path"] ?: @"";
        t.localPath  = row[@"local_path"];
        t.totalSize    = [row[@"size"] longLongValue];
        t.finishedSize = [row[@"finished_size"] longLongValue];
        t.speed        = [row[@"speed"] longLongValue];
        t.errorCode    = [row[@"error_code"] integerValue];
        switch ([row[@"status"] integerValue]) {
            case 0: t.state = BDPTaskStateWaiting; break;
            case 1: t.state = BDPTaskStateRunning; break;
            case 2: t.state = BDPTaskStatePaused; break;
            case 3: t.state = BDPTaskStateFinished; break;
            case 4: t.state = BDPTaskStateFailed; break;
            default: t.state = BDPTaskStateUnknown; break;
        }
        t.raw = row;
        [out addObject:t];
    }
    return out;
}

#pragma mark - error helpers

+ (NSError *)errorWithCode:(BDPError)code message:(NSString *)message engineCode:(uint32_t)engineCode {
    return [NSError errorWithDomain:BDPErrorDomain code:code
        userInfo:@{NSLocalizedDescriptionKey: message, @"code": @(engineCode)}];
}

+ (NSError *)errorWithCode:(BDPError)code message:(NSString *)message {
    return [self errorWithCode:code message:message engineCode:0];
}

#pragma mark - engine lifecycle

- (void)initializeEngineWithRuntimeDirectory:(NSString *)runtimeDirectory
                              dataDirectory:(NSString *)dataDirectory
                                 completion:(BDPErrorCompletion)completion {
    BDPInitSharedState();
    if (_engineInitialized) { completion(nil); return; }
    if (_shutdown) {
        completion([BDPClient errorWithCode:BDPErrorEngineCallFailed
            message:@"engine cannot be re-initialized after shutdown in one process"]);
        return;
    }

    BDPEngine *engine = [BDPEngine sharedEngine];
    NSError *error = nil;
    if (![engine loadFromRuntimeDirectory:runtimeDirectory error:&error]) {
        completion(error);
        return;
    }

    _dataDirectory = [dataDirectory copy];
    // APP_PARAM_ID_APP_CACHE_DIR=0. Verified upstream: without it the engine
    // falls back to the official client's store — exactly what credential
    // reuse needs, but production apps should pass an isolated directory.
    if (dataDirectory.length) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dataDirectory
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        engine.setParamById(0, dataDirectory.fileSystemRepresentation);
    }

    uint32_t ret = engine.globalInit(BDPLogTrampoline, BDPCommonEventTrampoline, "baidupan-xcframework");
    if (ret != 0) {
        completion([BDPClient errorWithCode:BDPErrorEngineCallFailed
            message:@"browser_engine_global_init failed" engineCode:ret]);
        return;
    }

    engine.setTaskCallback(false, BDPTaskEventStartTrampoline, BDPTaskEventProgressTrampoline,
                           BDPTaskEventEndTrampoline, BDPCmdChangeTrampoline, BDPCmdErrorTrampoline);

    _engineInitialized = YES;
    completion(nil);
}

- (void)initializeEngineWithRuntimeBundle:(NSBundle *)bundle
                            dataDirectory:(NSString *)dataDirectory
                               completion:(BDPErrorCompletion)completion {
    NSString *fwDir = [bundle.bundlePath stringByAppendingPathComponent:@"Contents/Frameworks"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:[fwDir stringByAppendingPathComponent:@"libbrowserengine.dylib"]]) {
        fwDir = [bundle.resourcePath stringByAppendingPathComponent:@"Runtime"];
    }
    [self initializeEngineWithRuntimeDirectory:fwDir dataDirectory:dataDirectory completion:completion];
}

- (NSString *)engineVersion {
    BDPEngine *engine = [BDPEngine sharedEngine];
    if (!engine.loaded || !engine.getVersion) return nil;
    const char *v = engine.getVersion();
    return v ? @(v) : nil;
}

- (void)shutdownEngine {
    if (!_engineInitialized) return;
    BDPEngine *engine = [BDPEngine sharedEngine];
    engine.electronBeginUninit();
    // Engine worker-thread teardown still crashes bare processes on exit
    // (libc++abi terminate) — call this, then exit() promptly. Do NOT keep
    // doing engine work after global_uninit returns.
    engine.globalUninit(BDPExitFinishedTrampoline);
    _engineInitialized = NO;
    _shutdown = YES;
}

#pragma mark - login

- (void)setLoginState:(BDPLoginState *)state completion:(BDPErrorCompletion)completion {
    if (!_engineInitialized) {
        completion([BDPClient errorWithCode:BDPErrorEngineNotInitialized message:@"engine not initialized"]);
        return;
    }
    BDPEngine *engine = [BDPEngine sharedEngine];
    uint32_t ret = engine.setLoginState([state engineJSON].UTF8String);
    if (ret != 0) {
        completion([BDPClient errorWithCode:BDPErrorEngineCallFailed
            message:@"set_login_state failed" engineCode:ret]);
        return;
    }
    self.loginState = state;
    completion(nil);
}

- (void)clearLoginStateWithCompletion:(BDPErrorCompletion)completion {
    BDPEngine *engine = [BDPEngine sharedEngine];
    uint32_t ret = engine.clearLoginState();
    self.loginState = nil;
    completion(ret == 0 ? nil : [BDPClient errorWithCode:BDPErrorEngineCallFailed
        message:@"clear_login_state failed" engineCode:ret]);
}

- (void)loadLoginStateFromOfficialStoreWithCompletion:
    (void (^)(BDPLoginState *state, NSError *error))completion {
    if (!_engineInitialized) {
        completion(nil, [BDPClient errorWithCode:BDPErrorEngineNotInitialized message:@"engine not initialized"]);
        return;
    }
    BDPEngine *engine = [BDPEngine sharedEngine];
    int32_t len = 0;
    const char *enc = engine.getSetting(false, "local_info", "userInfo", &len);
    if (!enc || len <= 0) {
        completion(nil, [BDPClient errorWithCode:BDPErrorServer
            message:@"no userInfo in engine store — official client never logged in here, or dataDirectory isolated"]);
        return;
    }
    NSString *cipher = @(enc);
    int32_t plen = 0;
    const char *plain = engine.decrypt(cipher.UTF8String, &plen);
    if (!plain || plen <= 0) {
        completion(nil, [BDPClient errorWithCode:BDPErrorServer message:@"decrypt(userInfo) failed"]);
        return;
    }
    NSData *d = [NSData dataWithBytes:plain length:plen];
    NSDictionary *u = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    BDPLoginState *state = [BDPLoginState stateFromOfficialUserInfo:u];
    if (!state) {
        completion(nil, [BDPClient errorWithCode:BDPErrorServer message:@"userInfo missing required fields"]);
        return;
    }
    completion(state, nil);
}

#pragma mark - sign_key & web login exchange (standalone login)

static NSString *const BDPWebUserAgent = @"netdisk;8.10.5;PC;PC-Mac;13.3;UniBaiduYunGuanJia";

static NSString *BDPPercentEncode(NSString *s) {
    static NSCharacterSet *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *cs = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [cs removeCharactersInString:@":/?#[]@!$&'()*+,;="];
        allowed = [cs copy];
    });
    return [s stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *BDPRandomHex32(void) {
    uint8_t bytes[16];
    arc4random_buf(bytes, sizeof(bytes));
    NSMutableString *out = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < 16; i++) [out appendFormat:@"%02x", bytes[i]];
    return out;
}

- (void)fetchSignKeyWithBDUSS:(NSString *)bduss
                       stoken:(NSString *)stoken
                   completion:(void (^)(NSString *signKey, NSDictionary *userInfo, NSError *error))completion {
    NSURL *url = [NSURL URLWithString:@"https://pan.baidu.com/api/report/user?channel=Mac_13.3_Uniyunguanjia_netdisk_1099a&clienttype=21&version=8.10.5"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    NSString *cookie = [NSString stringWithFormat:@"BDUSS=%@; STOKEN=%@", bduss, stoken];
    [req setValue:cookie forHTTPHeaderField:@"Cookie"];
    [req setValue:BDPWebUserAgent forHTTPHeaderField:@"User-Agent"];
    req.HTTPBody = [@"action=pc_uniyunguanjia_login" dataUsingEncoding:NSUTF8StringEncoding];
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
            if (error) { completion(nil, nil, error); return; }
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (![json isKindOfClass:NSDictionary.class]) {
                completion(nil, nil, [BDPClient errorWithCode:BDPErrorServer message:@"report/user: bad response"]);
                return;
            }
            NSInteger errNo = [json[@"errno"] integerValue];
            NSString *signKey = json[@"uinfo"];
            if (errNo != 0 || !signKey.length) {
                completion(nil, json, [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                    userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"report/user errno=%ld", (long)errNo],
                               @"errno": @(errNo)}]);
                return;
            }
            completion(signKey, json, nil);
        }] resume];
}

- (void)fetchLoginStatusWithBDUSS:(NSString *)bduss
                           stoken:(NSString *)stoken
                       completion:(void (^)(NSDictionary *loginInfo, NSError *error))completion {
    NSURL *url = [NSURL URLWithString:@"https://pan.baidu.com/api/loginStatus?channel=chunlei&clienttype=0&web=1&app_id=250528"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"GET";
    NSString *cookie = [NSString stringWithFormat:@"BDUSS=%@; STOKEN=%@", bduss, stoken];
    [req setValue:cookie forHTTPHeaderField:@"Cookie"];
    [req setValue:BDPWebUserAgent forHTTPHeaderField:@"User-Agent"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
            if (error) { completion(nil, error); return; }
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSDictionary *info = [json isKindOfClass:NSDictionary.class] ? json[@"login_info"] : nil;
            if (![info isKindOfClass:NSDictionary.class] || [json[@"errno"] integerValue] != 0) {
                NSInteger errNo = [json isKindOfClass:NSDictionary.class] ? [json[@"errno"] integerValue] : -1;
                completion(nil, [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                    userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"loginStatus errno=%ld", (long)errNo],
                               @"errno": @(errNo)}]);
                return;
            }
            completion(info, nil);
        }] resume];
}

- (void)loginStateFromWebCookiesWithBDUSS:(NSString *)bduss
                                   stoken:(NSString *)stoken
                               passStoken:(NSString *)passStoken
                               completion:(void (^)(BDPLoginState *state, NSError *error))completion {
    if (!bduss.length || !stoken.length) {
        completion(nil, [BDPClient errorWithCode:BDPErrorInvalidParameter message:@"BDUSS and STOKEN are required"]);
        return;
    }
    [self fetchLoginStatusWithBDUSS:bduss stoken:stoken completion:^(NSDictionary *info, NSError *error) {
        if (error) { completion(nil, error); return; }
        [self fetchSignKeyWithBDUSS:bduss stoken:stoken completion:^(NSString *signKey, NSDictionary *uinfo, NSError *skErr) {
            if (skErr) { completion(nil, skErr); return; }
            long long uk = [info[@"uk"] longLongValue];
            BDPLoginState *state = [[BDPLoginState alloc] initWithSignKey:signKey
                                                                    bduss:bduss
                                                                   stoken:stoken
                                                                       uk:uk
                                                                      wdr:BDPRandomHex32()
                                                                      mdr:BDPRandomHex32()];
            state.passStoken = passStoken;
            state.bdstoken   = info[@"bdstoken"];
            state.username   = info[@"username"];
            state.vipFlag    = [info[@"vip_type"] integerValue];
            state.vipLevel   = [info[@"vip_level"] integerValue];
            completion(state, nil);
        }];
    }];
}

#pragma mark - file ops

- (void)listDirectory:(NSString *)path
                  cid:(NSString *)cid
           startIndex:(NSInteger)startIndex
            pageCount:(NSInteger)pageCount
             sortType:(NSInteger)sortType
            isSortDesc:(BOOL)isSortDesc
           completion:(BDPFileListCompletion)completion {
    if (!_engineInitialized) {
        completion(nil, NO, [BDPClient errorWithCode:BDPErrorEngineNotInitialized message:@"engine not initialized"]);
        return;
    }
    BDPEngine *engine = [BDPEngine sharedEngine];
    int64_t cookie = -1;
    uint32_t ret = engine.fetchFileList(cid.UTF8String, path.UTF8String,
                                        (int32_t)startIndex, (int32_t)pageCount,
                                        (uint32_t)sortType, isSortDesc,
                                        &cookie, BDPFileListTrampoline);
    if (ret != 0) {
        completion(nil, NO, [BDPClient errorWithCode:BDPErrorEngineCallFailed
            message:@"fetch_file_list failed" engineCode:ret]);
        return;
    }
    os_unfair_lock_lock(&BDPStateLock);
    BDPPendingList[@((int32_t)cookie)] = [completion copy];
    os_unfair_lock_unlock(&BDPStateLock);
}

- (void)refreshCacheForCID:(NSString *)cid completion:(BDPErrorCompletion)completion {
    BDPEngine *engine = [BDPEngine sharedEngine];
    uint32_t ret = engine.refreshCache(0, cid.UTF8String);
    completion(ret == 0 ? nil : [BDPClient errorWithCode:BDPErrorEngineCallFailed
        message:@"refresh_cache failed" engineCode:ret]);
}

- (void)searchFilesWithKeyword:(NSString *)keyword
                           dir:(NSString *)dir
                           cid:(NSString *)cid
                    startIndex:(NSInteger)startIndex
                     pageCount:(NSInteger)pageCount
                      sortType:(NSInteger)sortType
                     isSortDesc:(BOOL)isSortDesc
                    completion:(BDPFileListCompletion)completion {
    if (!_engineInitialized) {
        completion(nil, NO, [BDPClient errorWithCode:BDPErrorEngineNotInitialized message:@"engine not initialized"]);
        return;
    }
    BDPEngine *engine = [BDPEngine sharedEngine];
    int64_t cookie = -1;
    uint32_t ret = engine.searchFileList(cid.UTF8String, keyword.UTF8String, "{}", 1,
                                         (int32_t)startIndex, (int32_t)pageCount,
                                         (uint32_t)sortType, isSortDesc,
                                         &cookie, BDPFileListTrampoline);
    if (ret != 0) {
        completion(nil, NO, [BDPClient errorWithCode:BDPErrorEngineCallFailed
            message:@"search_file_list failed" engineCode:ret]);
        return;
    }
    os_unfair_lock_lock(&BDPStateLock);
    BDPPendingList[@((int32_t)cookie)] = [completion copy];
    os_unfair_lock_unlock(&BDPStateLock);
}

#pragma mark - REST file operations & upload

- (void)ensureBdstokenWithCompletion:(void (^)(NSString *bdstoken, NSError *error))completion {
    if (!self.loginState) {
        completion(nil, [BDPClient errorWithCode:BDPErrorNotLoggedIn message:@"not logged in"]);
        return;
    }
    if (self.loginState.bdstoken.length) {
        completion(self.loginState.bdstoken, nil);
        return;
    }
    [self fetchLoginStatusWithBDUSS:self.loginState.bduss stoken:self.loginState.stoken
                         completion:^(NSDictionary *info, NSError *error) {
        if (error) { completion(nil, error); return; }
        NSString *tok = info[@"bdstoken"];
        if (!tok.length) {
            completion(nil, [BDPClient errorWithCode:BDPErrorServer message:@"missing bdstoken in loginStatus"]);
            return;
        }
        self.loginState.bdstoken = tok;
        if (!self.loginState.username.length && [info[@"username"] length]) {
            self.loginState.username = info[@"username"];
        }
        completion(tok, nil);
    }];
}

- (void)postPanAPI:(NSString *)endpoint
       queryParams:(NSDictionary<NSString *, NSString *> *)queryParams
        bodyParams:(NSDictionary<NSString *, NSString *> *)bodyParams
        completion:(void (^)(NSDictionary *json, NSError *error))completion {
    [self ensureBdstokenWithCompletion:^(NSString *bdstoken, NSError *tokErr) {
        if (tokErr) { completion(nil, tokErr); return; }

        NSMutableDictionary<NSString *, NSString *> *q = [NSMutableDictionary dictionaryWithDictionary:@{
            @"channel": @"chunlei",
            @"clienttype": @"0",
            @"web": @"1",
            @"app_id": @"250528",
            @"bdstoken": bdstoken,
        }];
        if (queryParams) [q addEntriesFromDictionary:queryParams];

        NSMutableArray<NSString *> *qPairs = [NSMutableArray array];
        for (NSString *k in q) {
            [qPairs addObject:[NSString stringWithFormat:@"%@=%@", k, BDPPercentEncode(q[k])]];
        }
        NSString *urlStr = [NSString stringWithFormat:@"https://pan.baidu.com%@?%@",
                            endpoint, [qPairs componentsJoinedByString:@"&"]];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        req.HTTPMethod = @"POST";
        NSString *cookie = [NSString stringWithFormat:@"BDUSS=%@; STOKEN=%@",
                              self.loginState.bduss, self.loginState.stoken];
        [req setValue:cookie forHTTPHeaderField:@"Cookie"];
        [req setValue:BDPWebUserAgent forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];

        NSMutableArray<NSString *> *bPairs = [NSMutableArray array];
        for (NSString *k in bodyParams) {
            [bPairs addObject:[NSString stringWithFormat:@"%@=%@", k, BDPPercentEncode(bodyParams[k] ?: @"")]];
        }
        req.HTTPBody = [[bPairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];

        [[[NSURLSession sharedSession] dataTaskWithRequest:req
            completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
                if (error) { completion(nil, error); return; }
                NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                if (![json isKindOfClass:NSDictionary.class]) {
                    completion(nil, [BDPClient errorWithCode:BDPErrorServer message:@"bad REST response"]);
                    return;
                }
                NSInteger errno_ = [json[@"errno"] integerValue];
                if (errno_ != 0) {
                    NSError *e = [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                        userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@ errno=%ld", endpoint, (long)errno_],
                                   @"errno": @(errno_)}];
                    completion(json, e);
                    return;
                }
                completion(json, nil);
            }] resume];
    }];
}

- (void)createDirectory:(NSString *)path completion:(BDPErrorCompletion)completion {
    [self createDirectoryAtPath:path completion:^(BDPFileItem *item, NSError *error) {
        completion(error);
    }];
}

- (void)createDirectoryAtPath:(NSString *)path completion:(BDPFileItemCompletion)completion {
    [self postPanAPI:@"/api/create"
         queryParams:@{@"a": @"commit"}
          bodyParams:@{@"path": path, @"isdir": @"1", @"size": @"0"}
          completion:^(NSDictionary *json, NSError *error) {
        if (error) { completion(nil, error); return; }
        completion([BDPFileItem itemWithRESTJSON:json], nil);
    }];
}

- (void)fileManagerOperation:(NSString *)opera filelist:(NSArray *)list completion:(BDPErrorCompletion)completion {
    NSError *serError = nil;
    NSData *listData = [NSJSONSerialization dataWithJSONObject:list options:0 error:&serError];
    if (!listData) { completion(serError); return; }
    NSString *listStr = [[NSString alloc] initWithData:listData encoding:NSUTF8StringEncoding];
    [self postPanAPI:@"/api/filemanager"
         queryParams:@{@"opera": opera, @"async": @"2"}
          bodyParams:@{@"filelist": listStr}
          completion:^(NSDictionary *json, NSError *error) { completion(error); }];
}

- (void)deleteFilesAtPaths:(NSArray<NSString *> *)paths completion:(BDPErrorCompletion)completion {
    [self fileManagerOperation:@"delete" filelist:paths completion:completion];
}

- (void)moveFilesAtPaths:(NSArray<NSString *> *)paths
             toDirectory:(NSString *)destDir
              completion:(BDPErrorCompletion)completion {
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *p in paths) {
        [list addObject:@{@"path": p, @"dest": destDir, @"newname": [p lastPathComponent]}];
    }
    [self fileManagerOperation:@"move" filelist:list completion:completion];
}

- (void)copyFilesAtPaths:(NSArray<NSString *> *)paths
             toDirectory:(NSString *)destDir
              completion:(BDPErrorCompletion)completion {
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *p in paths) {
        [list addObject:@{@"path": p, @"dest": destDir, @"newname": [p lastPathComponent]}];
    }
    [self fileManagerOperation:@"copy" filelist:list completion:completion];
}

- (void)renameFileAtPath:(NSString *)path
                 newName:(NSString *)newName
              completion:(BDPErrorCompletion)completion {
    [self fileManagerOperation:@"rename"
                      filelist:@[@{@"path": path, @"newname": newName}]
                    completion:completion];
}

static NSString *BDPDataMD5Hex(NSData *data) {
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

- (void)uploadChunkAtIndex:(NSUInteger)idx
                fileHandle:(NSFileHandle *)fh
                 chunkSize:(NSUInteger)chunkSize
                 blockMD5s:(NSMutableArray<NSString *> *)blockMD5s
                remotePath:(NSString *)remotePath
                  fileSize:(unsigned long long)fileSize
                  uploadId:(NSString *)uploadId
                  progress:(void (^)(double))progress
                completion:(BDPFileItemCompletion)completion {
    if (idx >= blockMD5s.count) {
        [fh closeFile];
        NSData *finalData = [NSJSONSerialization dataWithJSONObject:blockMD5s options:0 error:nil];
        NSString *finalStr = [[NSString alloc] initWithData:finalData encoding:NSUTF8StringEncoding];
        [self postPanAPI:@"/api/create"
             queryParams:@{@"a": @"commit"}
              bodyParams:@{
                  @"path": remotePath,
                  @"size": [NSString stringWithFormat:@"%llu", fileSize],
                  @"isdir": @"0",
                  @"rtype": @"3",
                  @"uploadid": uploadId,
                  @"block_list": finalStr,
              }
              completion:^(NSDictionary *crJson, NSError *crErr) {
            if (crErr) { completion(nil, crErr); return; }
            if (progress) progress(1.0);
            completion([BDPFileItem itemWithRESTJSON:crJson], nil);
        }];
        return;
    }

    @autoreleasepool {
        [fh seekToFileOffset:(unsigned long long)idx * chunkSize];
        NSData *chunk = [fh readDataOfLength:chunkSize] ?: [NSData data];
        NSString *boundary = [@"----BDPBoundary" stringByAppendingString:[[NSUUID UUID] UUIDString]];
        NSMutableData *body = [NSMutableData data];
        [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"blob\"\r\nContent-Type: application/octet-stream\r\n\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:chunk];
        [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];

        NSString *upURL = [NSString stringWithFormat:@"https://d.pcs.baidu.com/rest/2.0/pcs/superfile2?method=upload&app_id=250528&channel=chunlei&clienttype=0&web=1&path=%@&uploadid=%@&partseq=%lu",
                           BDPPercentEncode(remotePath), BDPPercentEncode(uploadId), (unsigned long)idx];
        NSMutableURLRequest *upReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:upURL]];
        upReq.HTTPMethod = @"POST";
        NSString *cookie = [NSString stringWithFormat:@"BDUSS=%@; STOKEN=%@",
                              self.loginState.bduss, self.loginState.stoken];
        [upReq setValue:cookie forHTTPHeaderField:@"Cookie"];
        [upReq setValue:BDPWebUserAgent forHTTPHeaderField:@"User-Agent"];
        [upReq setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary]
     forHTTPHeaderField:@"Content-Type"];
        upReq.HTTPBody = body;

        [[[NSURLSession sharedSession] dataTaskWithRequest:upReq
            completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err) { [fh closeFile]; completion(nil, err); return; }
            NSDictionary *j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSString *partMD5 = [j isKindOfClass:NSDictionary.class] ? j[@"md5"] : nil;
            if (!partMD5.length) {
                [fh closeFile];
                NSInteger eno = [j isKindOfClass:NSDictionary.class] ? [j[@"error_code"] integerValue] : -1;
                completion(nil, [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                    userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"superfile2 failed errno=%ld", (long)eno],
                               @"errno": @(eno)}]);
                return;
            }
            blockMD5s[idx] = partMD5;
            if (progress) progress((double)(idx + 1) / (double)blockMD5s.count);
            [self uploadChunkAtIndex:idx + 1
                          fileHandle:fh
                           chunkSize:chunkSize
                           blockMD5s:blockMD5s
                          remotePath:remotePath
                            fileSize:fileSize
                            uploadId:uploadId
                            progress:progress
                          completion:completion];
        }] resume];
    }
}

- (void)uploadFileAtURL:(NSURL *)fileURL
            toDirectory:(NSString *)remoteDirectory
               filename:(NSString *)filename
               progress:(void (^)(double))progress
             completion:(BDPFileItemCompletion)completion {
    if (!self.loginState) {
        completion(nil, [BDPClient errorWithCode:BDPErrorNotLoggedIn message:@"not logged in"]);
        return;
    }
    NSError *readErr = nil;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingFromURL:fileURL error:&readErr];
    if (!fh) { completion(nil, readErr); return; }

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:fileURL.path error:&readErr];
    if (!attrs) { [fh closeFile]; completion(nil, readErr); return; }
    unsigned long long fileSize = [attrs fileSize];

    NSString *name = filename.length ? filename : fileURL.lastPathComponent;
    NSString *dir = [remoteDirectory isEqualToString:@"/"] ? @"" : remoteDirectory;
    NSString *remotePath = [dir stringByAppendingPathComponent:name];
    if (![remotePath hasPrefix:@"/"]) remotePath = [@"/" stringByAppendingString:remotePath];

    const NSUInteger chunkSize = 4 * 1024 * 1024;
    NSMutableArray<NSString *> *blockMD5s = [NSMutableArray array];
    if (fileSize == 0) {
        [blockMD5s addObject:BDPDataMD5Hex([NSData data])];
    } else {
        while (true) {
            @autoreleasepool {
                NSData *chunk = [fh readDataOfLength:chunkSize];
                if (chunk.length == 0) break;
                [blockMD5s addObject:BDPDataMD5Hex(chunk)];
            }
        }
    }
    [fh seekToFileOffset:0];

    NSData *blockJsonData = [NSJSONSerialization dataWithJSONObject:blockMD5s options:0 error:nil];
    NSString *blockJson = [[NSString alloc] initWithData:blockJsonData encoding:NSUTF8StringEncoding];

    [self postPanAPI:@"/api/precreate"
         queryParams:nil
          bodyParams:@{
              @"path": remotePath,
              @"size": [NSString stringWithFormat:@"%llu", fileSize],
              @"isdir": @"0",
              @"autoinit": @"1",
              @"rtype": @"3",
              @"block_list": blockJson,
          }
          completion:^(NSDictionary *preJson, NSError *preErr) {
        if (preErr) { [fh closeFile]; completion(nil, preErr); return; }
        NSInteger returnType = [preJson[@"return_type"] integerValue];
        NSString *uploadId = preJson[@"uploadid"] ?: @"";

        if (returnType == 2) {
            [self uploadChunkAtIndex:blockMD5s.count
                          fileHandle:fh
                           chunkSize:chunkSize
                           blockMD5s:blockMD5s
                          remotePath:remotePath
                            fileSize:fileSize
                            uploadId:uploadId
                            progress:progress
                          completion:completion];
            return;
        }

        [self uploadChunkAtIndex:0
                      fileHandle:fh
                       chunkSize:chunkSize
                       blockMD5s:blockMD5s
                      remotePath:remotePath
                        fileSize:fileSize
                        uploadId:uploadId
                        progress:progress
                      completion:completion];
    }];
}

#pragma mark - streaming M3U8

- (void)requestStreamingM3U8ForPath:(NSString *)serverPath
                            quality:(NSString *)quality
                            adToken:(nullable NSString *)adToken
                         completion:(BDPStringCompletion)completion {
    if (!self.loginState) {
        completion(nil, [BDPClient errorWithCode:BDPErrorNotLoggedIn message:@"not logged in"]);
        return;
    }
    NSString *qType = quality.length ? quality : @"M3U8_AUTO_720";
    NSMutableString *urlStr = [NSMutableString stringWithFormat:
        @"https://pan.baidu.com/api/streaming?path=%@&type=%@&app_id=250528&clienttype=0&channel=chunlei&web=1",
        BDPPercentEncode(serverPath), BDPPercentEncode(qType)];
    if (adToken.length) {
        [urlStr appendFormat:@"&adToken=%@", BDPPercentEncode(adToken)];
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.HTTPMethod = @"GET";
    NSString *cookie = [NSString stringWithFormat:@"BDUSS=%@; STOKEN=%@",
                          self.loginState.bduss, self.loginState.stoken];
    [req setValue:cookie forHTTPHeaderField:@"Cookie"];
    [req setValue:BDPWebUserAgent forHTTPHeaderField:@"User-Agent"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        if (error) { completion(nil, error); return; }
        NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (text && [text hasPrefix:@"#EXTM3U"]) {
            completion(text, nil);
            return;
        }
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if ([json isKindOfClass:NSDictionary.class]) {
            NSString *nextAdToken = json[@"adToken"];
            if (!adToken.length && [nextAdToken isKindOfClass:NSString.class] && nextAdToken.length) {
                NSTimeInterval waitSec = [json[@"ltime"] doubleValue];
                if (waitSec < 0) waitSec = 0;
                if (waitSec > 16) waitSec = 16;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitSec * NSEC_PER_SEC)),
                               dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    [self requestStreamingM3U8ForPath:serverPath quality:qType adToken:nextAdToken completion:completion];
                });
                return;
            }
            NSInteger eno = [json[@"errno"] integerValue];
            completion(nil, [NSError errorWithDomain:BDPErrorDomain code:BDPErrorServer
                userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"/api/streaming errno=%ld", (long)eno],
                           @"errno": @(eno)}]);
            return;
        }
        completion(nil, [BDPClient errorWithCode:BDPErrorServer message:@"unexpected /api/streaming response"]);
    }] resume];
}

- (void)fetchStreamingM3U8ForPath:(NSString *)serverPath
                          quality:(NSString *)quality
                       completion:(BDPStringCompletion)completion {
    NSArray<NSString *> *fallbacks;
    if (quality.length) {
        if ([quality isEqualToString:@"M3U8_AUTO_1080"]) {
            fallbacks = @[@"M3U8_AUTO_1080", @"M3U8_AUTO_720", @"M3U8_AUTO_480"];
        } else if ([quality isEqualToString:@"M3U8_AUTO_720"]) {
            fallbacks = @[@"M3U8_AUTO_720", @"M3U8_AUTO_480", @"M3U8_AUTO_360"];
        } else {
            fallbacks = @[quality, @"M3U8_AUTO_480"];
        }
    } else {
        fallbacks = @[@"M3U8_AUTO_720", @"M3U8_AUTO_480"];
    }
    [self tryStreamingQualities:fallbacks index:0 path:serverPath completion:completion];
}

- (void)tryStreamingQualities:(NSArray<NSString *> *)qualities
                        index:(NSUInteger)idx
                         path:(NSString *)serverPath
                   completion:(BDPStringCompletion)completion {
    if (idx >= qualities.count) {
        completion(nil, [BDPClient errorWithCode:BDPErrorServer message:@"no streaming quality available"]);
        return;
    }
    [self requestStreamingM3U8ForPath:serverPath quality:qualities[idx] adToken:nil
                           completion:^(NSString *m3u8, NSError *error) {
        if (m3u8.length) {
            completion(m3u8, nil);
            return;
        }
        if (idx + 1 < qualities.count) {
            [self tryStreamingQualities:qualities index:idx + 1 path:serverPath completion:completion];
        } else {
            completion(nil, error);
        }
    }];
}

#pragma mark - download

- (void)enqueueDownloads:(NSArray<BDPDownloadRequest *> *)requests
                     cid:(NSString *)cid
              completion:(BDPErrorCompletion)completion {
    if (!_engineInitialized) {
        completion([BDPClient errorWithCode:BDPErrorEngineNotInitialized message:@"engine not initialized"]);
        return;
    }
    if (!requests.count) {
        completion([BDPClient errorWithCode:BDPErrorInvalidParameter message:@"empty requests"]);
        return;
    }
    NSMutableArray *tasks = [NSMutableArray array];
    for (BDPDownloadRequest *req in requests) {
        if (!req.serverPath.length || !req.localDirectory.length) {
            completion([BDPClient errorWithCode:BDPErrorInvalidParameter
                message:@"BDPDownloadRequest needs serverPath and localDirectory"]);
            return;
        }
        NSMutableDictionary *task = [@{
            @"size": @(req.size),
            @"server_path": req.serverPath,
            @"is_dir": @(req.isDir ? 1 : 0),
            @"local_path": req.localDirectory,
        } mutableCopy];
        if (req.md5.length) task[@"md5"] = req.md5;
        [tasks addObject:task];
    }
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:tasks options:0 error:nil];
    NSString *json = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
    BDPEngine *engine = [BDPEngine sharedEngine];
    uint32_t ret = engine.downloadSelfFiles(cid.UTF8String, json.UTF8String);
    completion(ret == 0 ? nil : [BDPClient errorWithCode:BDPErrorEngineCallFailed
        message:@"download_self_files failed" engineCode:ret]);
}

- (void)pauseTaskWithID:(NSString *)taskId completion:(BDPErrorCompletion)completion {
    BDPEngine *engine = [BDPEngine sharedEngine];
    NSString *ids = [NSString stringWithFormat:@"[%@]", taskId];
    uint32_t ret = engine.pauseTask("0", false, ids.UTF8String);
    completion(ret == 0 ? nil : [BDPClient errorWithCode:BDPErrorEngineCallFailed message:@"pause_task failed" engineCode:ret]);
}

- (void)resumeTaskWithID:(NSString *)taskId completion:(BDPErrorCompletion)completion {
    BDPEngine *engine = [BDPEngine sharedEngine];
    NSString *ids = [NSString stringWithFormat:@"[%@]", taskId];
    uint32_t ret = engine.enqueueTask("0", false, ids.UTF8String);
    completion(ret == 0 ? nil : [BDPClient errorWithCode:BDPErrorEngineCallFailed message:@"enqueue_task failed" engineCode:ret]);
}

- (void)deleteTaskWithID:(NSString *)taskId deleteFile:(BOOL)deleteFile completion:(BDPErrorCompletion)completion {
    BDPEngine *engine = [BDPEngine sharedEngine];
    NSString *ids = [NSString stringWithFormat:@"[%@]", taskId];
    uint32_t ret = engine.deleteTask("0", false, ids.UTF8String, deleteFile);
    completion(ret == 0 ? nil : [BDPClient errorWithCode:BDPErrorEngineCallFailed message:@"delete_task failed" engineCode:ret]);
}

- (void)fetchTaskItemsForCID:(NSString *)cid
                    isUpload:(BOOL)isUpload
                        type:(NSInteger)type
                  startIndex:(NSInteger)startIndex
                   pageCount:(NSInteger)pageCount
                  completion:(BDPTaskListCompletion)completion {
    if (!_engineInitialized) {
        completion(nil, [BDPClient errorWithCode:BDPErrorEngineNotInitialized message:@"engine not initialized"]);
        return;
    }
    BDPEngine *engine = [BDPEngine sharedEngine];
    int64_t cookie = -1;
    uint32_t ret = engine.getTaskItems(cid.UTF8String, isUpload, (uint32_t)type,
                                       (int32_t)startIndex, (int32_t)pageCount,
                                       BDPTaskItemsTrampoline, &cookie);
    if (ret != 0) {
        completion(nil, [BDPClient errorWithCode:BDPErrorEngineCallFailed message:@"get_task_items failed" engineCode:ret]);
        return;
    }
    os_unfair_lock_lock(&BDPStateLock);
    BDPPendingTasks[@(cookie)] = [completion copy];
    os_unfair_lock_unlock(&BDPStateLock);
}

#pragma mark - quota

- (void)fetchQuotaWithCompletion:(BDPQuotaCompletion)completion {
    os_unfair_lock_lock(&BDPStateLock);
    BOOL valid = BDPQuotaValid;
    long long total = BDPQuotaTotal, used = BDPQuotaUsed;
    os_unfair_lock_unlock(&BDPStateLock);
    if (valid && total > 0) {
        dispatch_async(BDPCallbackQueue, ^{ completion(total, used, nil); });
        return;
    }
    if (!self.loginState) {
        dispatch_async(BDPCallbackQueue, ^{
            completion(-1, -1, [BDPClient errorWithCode:BDPErrorNotLoggedIn message:@"not logged in"]);
        });
        return;
    }
    NSURL *url = [NSURL URLWithString:@"https://pan.baidu.com/api/quota?checkexpire=1&checkfree=1&channel=chunlei&clienttype=0&web=1&app_id=250528"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"GET";
    NSString *cookie = [NSString stringWithFormat:@"BDUSS=%@; STOKEN=%@",
                          self.loginState.bduss, self.loginState.stoken];
    [req setValue:cookie forHTTPHeaderField:@"Cookie"];
    [req setValue:BDPWebUserAgent forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        if (error) { completion(-1, -1, error); return; }
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class] || [json[@"errno"] integerValue] != 0) {
            completion(-1, -1, [BDPClient errorWithCode:BDPErrorServer message:@"quota query failed"]);
            return;
        }
        long long t = [json[@"total"] longLongValue];
        long long u = [json[@"used"] longLongValue];
        os_unfair_lock_lock(&BDPStateLock);
        BDPQuotaValid = YES; BDPQuotaTotal = t; BDPQuotaUsed = u;
        os_unfair_lock_unlock(&BDPStateLock);
        completion(t, u, nil);
    }] resume];
}

@end
