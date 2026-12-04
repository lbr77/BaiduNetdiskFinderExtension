//
//  BDPModels.h
//  BaiduPan — XCFramework wrapper over BaiduNetdisk libbrowserengine
//
//  Data models shared by login / file ops / download APIs.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Errors

FOUNDATION_EXPORT NSErrorDomain const BDPErrorDomain;

typedef NS_ENUM(NSInteger, BDPError) {
    BDPErrorEngineNotInitialized = -1000,
    BDPErrorEngineLoadFailed     = -1001,
    BDPErrorNotLoggedIn          = -1002,
    BDPErrorEngineCallFailed     = -1003,  // engine returned non-zero BrowserCode; userInfo[@"code"] holds it
    BDPErrorTimeout              = -1004,
    BDPErrorInvalidParameter     = -1005,
    BDPErrorServer               = -1006,  // pan.baidu.com returned errno != 0; userInfo[@"errno"] holds it
};

#pragma mark - Login state

/// Mirrors the exact JSON shape libbrowserengine expects in
/// browser_engine_set_login_state(). All string fields required unless marked.
@interface BDPLoginState : NSObject <NSSecureCoding>
@property (nonatomic, copy) NSString *signKey;     // server-issued, from pc_uniyunguanjia_login
@property (nonatomic, copy) NSString *bduss;       // BDUSS cookie value
@property (nonatomic, copy) NSString *stoken;      // STOKEN cookie value
@property (nonatomic, copy, nullable) NSString *passStoken;
@property (nonatomic, copy, nullable) NSString *bdstoken;
@property (nonatomic, copy, nullable) NSString *username;
@property (nonatomic, assign) NSInteger vipFlag;
@property (nonatomic, assign) NSInteger vipLevel;
@property (nonatomic, assign) long long uk;        // user id
@property (nonatomic, copy) NSString *wdr;
@property (nonatomic, copy) NSString *mdr;

/// Serialized JSON exactly as browser_engine_set_login_state() consumes.
- (NSString *)engineJSON;

/// Parse from the decrypted "userInfo" blob of the official client store
/// (what browser_engine_decrypt returns for local_info/userInfo).
+ (nullable instancetype)stateFromOfficialUserInfo:(NSDictionary *)userInfo;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithSignKey:(NSString *)signKey
                          bduss:(NSString *)bduss
                         stoken:(NSString *)stoken
                             uk:(long long)uk
                            wdr:(NSString *)wdr
                            mdr:(NSString *)mdr NS_DESIGNATED_INITIALIZER;
@end

#pragma mark - File item

/// One entry of browser_engine_fetch_file_list() — engine returns JSON array
/// of these as strings; we keep raw values verbatim (engine uses stringly-typed JSON).
@interface BDPFileItem : NSObject <NSSecureCoding>
@property (nonatomic, copy) NSString *fsId;
@property (nonatomic, copy) NSString *serverPath;
@property (nonatomic, copy) NSString *serverFilename; // last path component
@property (nonatomic, copy, nullable) NSString *md5;
@property (nonatomic, assign) BOOL isDir;
@property (nonatomic, assign) long long size;
@property (nonatomic, assign) long long serverMtime;
@property (nonatomic, assign) long long serverCtime;
@property (nonatomic, assign) NSInteger category;
@property (nonatomic, copy) NSDictionary *raw; // untouched engine JSON for forward-compat

+ (nullable instancetype)itemWithEngineJSON:(NSDictionary *)json;
+ (nullable instancetype)itemWithRESTJSON:(NSDictionary *)json;
@end

#pragma mark - Download task

typedef NS_ENUM(NSInteger, BDPTaskState) {
    BDPTaskStateUnknown    = -1,
    BDPTaskStateWaiting    = 0,
    BDPTaskStateRunning    = 1,
    BDPTaskStatePaused     = 2,
    BDPTaskStateFinished   = 3,
    BDPTaskStateFailed     = 4,
};

@interface BDPTaskItem : NSObject <NSSecureCoding>
@property (nonatomic, copy) NSString *taskId;
@property (nonatomic, copy) NSString *serverPath;
@property (nonatomic, copy, nullable) NSString *localPath;
@property (nonatomic, assign) long long totalSize;
@property (nonatomic, assign) long long finishedSize;
@property (nonatomic, assign) long long speed;      // bytes/sec, if reported
@property (nonatomic, assign) BDPTaskState state;
@property (nonatomic, assign) NSInteger errorCode;
@property (nonatomic, copy) NSDictionary *raw;
@end

/// Input for enqueueing a download — mirrors the official client's task JSON.
@interface BDPDownloadRequest : NSObject <NSSecureCoding>
@property (nonatomic, copy) NSString *serverPath;
@property (nonatomic, copy) NSString *localDirectory; // engine writes <localDirectory>/<filename>
@property (nonatomic, copy, nullable) NSString *md5;  // optional but recommended
@property (nonatomic, assign) long long size;
@property (nonatomic, assign) BOOL isDir;

- (instancetype)initWithServerPath:(NSString *)serverPath
                    localDirectory:(NSString *)localDirectory;
@end

NS_ASSUME_NONNULL_END
