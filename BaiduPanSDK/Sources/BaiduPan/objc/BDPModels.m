//
//  BDPModels.m
//

#import "BDPModels.h"

NSErrorDomain const BDPErrorDomain = @"com.baidupan.BDPError";

#pragma mark - BDPLoginState

@implementation BDPLoginState

- (instancetype)initWithSignKey:(NSString *)signKey
                          bduss:(NSString *)bduss
                         stoken:(NSString *)stoken
                             uk:(long long)uk
                            wdr:(NSString *)wdr
                            mdr:(NSString *)mdr {
    self = [super init];
    if (self) {
        _signKey = [signKey copy];
        _bduss = [bduss copy];
        _stoken = [stoken copy];
        _uk = uk;
        _wdr = [wdr copy];
        _mdr = [mdr copy];
    }
    return self;
}

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithCoder:(NSCoder *)coder {
    NSString *signKey = [coder decodeObjectOfClass:NSString.class forKey:@"signKey"];
    NSString *bduss   = [coder decodeObjectOfClass:NSString.class forKey:@"bduss"];
    NSString *stoken  = [coder decodeObjectOfClass:NSString.class forKey:@"stoken"];
    NSString *wdr     = [coder decodeObjectOfClass:NSString.class forKey:@"wdr"];
    NSString *mdr     = [coder decodeObjectOfClass:NSString.class forKey:@"mdr"];
    long long uk      = [coder decodeInt64ForKey:@"uk"];
    if (!signKey || !bduss || !stoken || !wdr || !mdr) return nil;
    self = [self initWithSignKey:signKey bduss:bduss stoken:stoken uk:uk wdr:wdr mdr:mdr];
    if (self) {
        _passStoken = [coder decodeObjectOfClass:NSString.class forKey:@"passStoken"];
        _bdstoken   = [coder decodeObjectOfClass:NSString.class forKey:@"bdstoken"];
        _username   = [coder decodeObjectOfClass:NSString.class forKey:@"username"];
        _vipFlag  = [coder decodeIntegerForKey:@"vipFlag"];
        _vipLevel = [coder decodeIntegerForKey:@"vipLevel"];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_signKey forKey:@"signKey"];
    [coder encodeObject:_bduss forKey:@"bduss"];
    [coder encodeObject:_stoken forKey:@"stoken"];
    [coder encodeObject:_passStoken forKey:@"passStoken"];
    [coder encodeObject:_bdstoken forKey:@"bdstoken"];
    [coder encodeObject:_username forKey:@"username"];
    [coder encodeObject:_wdr forKey:@"wdr"];
    [coder encodeObject:_mdr forKey:@"mdr"];
    [coder encodeInt64:_uk forKey:@"uk"];
    [coder encodeInteger:_vipFlag forKey:@"vipFlag"];
    [coder encodeInteger:_vipLevel forKey:@"vipLevel"];
}

- (NSString *)engineJSON {
    // Exact shape verified against core.asar: sign_key/bduss/stoken/pass_stoken/
    // vip_flag/vip_level/uk/wdr/mdr + cookies array. uk must be a NUMBER.
    NSDictionary *json = @{
        @"sign_key": _signKey,
        @"bduss": _bduss,
        @"stoken": _stoken,
        @"pass_stoken": _passStoken ?: @"",
        @"vip_flag": @(_vipFlag),
        @"vip_level": @(_vipLevel),
        @"uk": @(_uk),
        @"wdr": _wdr,
        @"mdr": _mdr,
        @"cookies": @[
            [NSString stringWithFormat:@"BDUSS=%@", _bduss],
            [NSString stringWithFormat:@"STOKEN=%@", _stoken],
        ],
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

+ (instancetype)stateFromOfficialUserInfo:(NSDictionary *)u {
    NSString *signKey = u[@"sign_key"];
    NSString *bduss   = u[@"BDUSS"];
    NSString *stoken  = u[@"STOKEN"];
    id ukRaw = u[@"uk"];
    NSString *wdr = u[@"wdr"];
    NSString *mdr = u[@"mdr"];
    if (!signKey.length || !bduss.length || !stoken.length || !ukRaw || !wdr.length || !mdr.length) {
        return nil;
    }
    BDPLoginState *state = [[BDPLoginState alloc] initWithSignKey:signKey
                                                            bduss:bduss
                                                           stoken:stoken
                                                               uk:[ukRaw longLongValue]
                                                              wdr:wdr
                                                              mdr:mdr];
    state.passStoken = u[@"PASS_STOKEN"];
    state.username   = u[@"name"] ?: u[@"uname"] ?: u[@"nickName"];
    state.vipFlag  = [u[@"vip_flag"] integerValue];
    state.vipLevel = [u[@"vip_level"] integerValue];
    return state;
}

@end

#pragma mark - BDPFileItem

@implementation BDPFileItem

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super init];
    if (self) {
        _fsId           = [coder decodeObjectOfClass:NSString.class forKey:@"fsId"] ?: @"";
        _serverPath     = [coder decodeObjectOfClass:NSString.class forKey:@"serverPath"] ?: @"";
        _serverFilename = [coder decodeObjectOfClass:NSString.class forKey:@"serverFilename"] ?: @"";
        _md5            = [coder decodeObjectOfClass:NSString.class forKey:@"md5"];
        _isDir          = [coder decodeBoolForKey:@"isDir"];
        _size           = [coder decodeInt64ForKey:@"size"];
        _serverMtime    = [coder decodeInt64ForKey:@"serverMtime"];
        _serverCtime    = [coder decodeInt64ForKey:@"serverCtime"];
        _category       = [coder decodeIntegerForKey:@"category"];
        _raw            = @{};
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_fsId forKey:@"fsId"];
    [coder encodeObject:_serverPath forKey:@"serverPath"];
    [coder encodeObject:_serverFilename forKey:@"serverFilename"];
    [coder encodeObject:_md5 forKey:@"md5"];
    [coder encodeBool:_isDir forKey:@"isDir"];
    [coder encodeInt64:_size forKey:@"size"];
    [coder encodeInt64:_serverMtime forKey:@"serverMtime"];
    [coder encodeInt64:_serverCtime forKey:@"serverCtime"];
    [coder encodeInteger:_category forKey:@"category"];
}

+ (instancetype)itemWithEngineJSON:(NSDictionary *)json {
    id fsIdRaw = json[@"fs_id"];
    NSString *fsId = [fsIdRaw isKindOfClass:NSString.class] ? fsIdRaw : [fsIdRaw respondsToSelector:@selector(stringValue)] ? [fsIdRaw stringValue] : nil;
    NSString *path = json[@"server_path"];
    if (!fsId.length || !path.length) return nil;
    BDPFileItem *item = [[BDPFileItem alloc] init];
    item->_fsId = [fsId copy];
    item->_serverPath = [path copy];
    item->_serverFilename = [path lastPathComponent];
    item->_md5 = [json[@"md5"] length] ? json[@"md5"] : nil;
    item->_isDir = [json[@"is_dir"] integerValue] == 1;
    item->_size = [json[@"size"] longLongValue];
    item->_serverMtime = [json[@"server_mtime"] longLongValue];
    item->_serverCtime = [json[@"server_ctime"] longLongValue];
    item->_category = [json[@"category"] integerValue];
    item->_raw = [json copy];
    return item;
}

+ (instancetype)itemWithRESTJSON:(NSDictionary *)json {
    id fsIdRaw = json[@"fs_id"];
    NSString *fsId = [fsIdRaw isKindOfClass:NSString.class] ? fsIdRaw : [fsIdRaw respondsToSelector:@selector(stringValue)] ? [fsIdRaw stringValue] : nil;
    NSString *path = json[@"path"] ?: json[@"name"];
    if (!fsId.length || !path.length) return nil;
    BDPFileItem *item = [[BDPFileItem alloc] init];
    item->_fsId = [fsId copy];
    item->_serverPath = [path copy];
    item->_serverFilename = [json[@"server_filename"] length] ? json[@"server_filename"] : [path lastPathComponent];
    item->_md5 = [json[@"md5"] length] ? json[@"md5"] : nil;
    item->_isDir = [json[@"isdir"] integerValue] == 1;
    item->_size = [json[@"size"] longLongValue];
    item->_serverMtime = [json[@"mtime"] longLongValue];
    item->_serverCtime = [json[@"ctime"] longLongValue];
    item->_category = [json[@"category"] integerValue];
    item->_raw = [json copy];
    return item;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<BDPFileItem %@ %@ %lldB>", _isDir ? @"dir" : @"file", _serverPath, _size];
}

@end

#pragma mark - BDPTaskItem

@implementation BDPTaskItem
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super init];
    if (self) {
        _taskId       = [coder decodeObjectOfClass:NSString.class forKey:@"taskId"] ?: @"";
        _serverPath   = [coder decodeObjectOfClass:NSString.class forKey:@"serverPath"] ?: @"";
        _localPath    = [coder decodeObjectOfClass:NSString.class forKey:@"localPath"];
        _totalSize    = [coder decodeInt64ForKey:@"totalSize"];
        _finishedSize = [coder decodeInt64ForKey:@"finishedSize"];
        _speed        = [coder decodeInt64ForKey:@"speed"];
        _state        = [coder decodeIntegerForKey:@"state"];
        _errorCode    = [coder decodeIntegerForKey:@"errorCode"];
        _raw          = @{};
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_taskId forKey:@"taskId"];
    [coder encodeObject:_serverPath forKey:@"serverPath"];
    [coder encodeObject:_localPath forKey:@"localPath"];
    [coder encodeInt64:_totalSize forKey:@"totalSize"];
    [coder encodeInt64:_finishedSize forKey:@"finishedSize"];
    [coder encodeInt64:_speed forKey:@"speed"];
    [coder encodeInteger:_state forKey:@"state"];
    [coder encodeInteger:_errorCode forKey:@"errorCode"];
}
@end

#pragma mark - BDPDownloadRequest

@implementation BDPDownloadRequest
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithCoder:(NSCoder *)coder {
    NSString *sp = [coder decodeObjectOfClass:NSString.class forKey:@"serverPath"] ?: @"";
    NSString *ld = [coder decodeObjectOfClass:NSString.class forKey:@"localDirectory"] ?: @"";
    self = [self initWithServerPath:sp localDirectory:ld];
    if (self) {
        _md5   = [coder decodeObjectOfClass:NSString.class forKey:@"md5"];
        _size  = [coder decodeInt64ForKey:@"size"];
        _isDir = [coder decodeBoolForKey:@"isDir"];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_serverPath forKey:@"serverPath"];
    [coder encodeObject:_localDirectory forKey:@"localDirectory"];
    [coder encodeObject:_md5 forKey:@"md5"];
    [coder encodeInt64:_size forKey:@"size"];
    [coder encodeBool:_isDir forKey:@"isDir"];
}

- (instancetype)initWithServerPath:(NSString *)serverPath
                    localDirectory:(NSString *)localDirectory {
    self = [super init];
    if (self) {
        _serverPath = [serverPath copy];
        _localDirectory = [localDirectory copy];
    }
    return self;
}

@end
