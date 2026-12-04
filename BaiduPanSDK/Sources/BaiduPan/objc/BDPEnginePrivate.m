//
//  BDPEnginePrivate.m
//

#import "BDPEnginePrivate.h"
#import <dlfcn.h>

@implementation BDPEngine {
    void *_handle;
}

+ (instancetype)sharedEngine {
    static BDPEngine *engine;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ engine = [[BDPEngine alloc] init]; });
    return engine;
}

static void *BDPResolve(void *handle, const char *name, NSError **error) {
    void *sym = dlsym(handle, name);
    if (!sym && error) {
        *error = [NSError errorWithDomain:@"BDPErrorDomain" code:-1001
                                 userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"dlsym(%s) failed: %s", name, dlerror()]}];
    }
    return sym;
}

- (BOOL)loadFromRuntimeDirectory:(NSString *)runtimeDirectory error:(NSError **)error {
    if (_loaded) return YES;

    NSString *path = [runtimeDirectory stringByAppendingPathComponent:@"libbrowserengine.dylib"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = [NSError errorWithDomain:@"BDPErrorDomain" code:-1001
                            userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:@"libbrowserengine.dylib not found in %@", runtimeDirectory]}];
        return NO;
    }
    // RTLD_LOCAL: sibling dylibs resolve dladdr-relative to libbrowserengine's
    // own path. RTLD_GLOBAL interposes openssl/cronet symbols across siblings
    // and breaks response parsing (list fails 99998 failparse — verified).
    _handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (!_handle) {
        if (error) *error = [NSError errorWithDomain:@"BDPErrorDomain" code:-1001
                            userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:@"dlopen failed: %s", dlerror()]}];
        return NO;
    }

#define BIND(field, sym) do { \
        field = (typeof(field))BDPResolve(_handle, sym, error); \
        if (!field) return NO; \
    } while (0)

    BIND(_getVersion,         "browser_engine_get_version");
    BIND(_globalInit,         "browser_engine_global_init");
    BIND(_globalUninit,       "browser_engine_global_uninit");
    BIND(_electronBeginUninit,"browser_engine_electron_begin_uninit");
    BIND(_freeStr,            "browser_engine_free");
    BIND(_setLoginState,      "browser_engine_set_login_state");
    BIND(_clearLoginState,    "browser_engine_clear_login_state");
    BIND(_setConfig,          "browser_engine_set_config");
    BIND(_setParamById,       "browser_engine_set_param_by_id");
    BIND(_getParamById,       "browser_engine_get_param_by_id");
    BIND(_getSetting,         "browser_engine_get_setting");
    BIND(_setSetting,         "browser_engine_set_setting");
    BIND(_decrypt,            "browser_engine_decrypt");
    BIND(_encrypt,            "browser_engine_encrypt");
    BIND(_fetchFileList,      "browser_engine_fetch_file_list");
    BIND(_searchFileList,     "browser_engine_search_file_list");
    BIND(_refreshCache,       "browser_engine_refresh_cache");
    BIND(_downloadSelfFiles,  "browser_engine_download_self_files");
    BIND(_setTaskCallback,    "browser_engine_set_task_callback");
    BIND(_getTaskItems,       "browser_engine_get_task_items");
    BIND(_pauseTask,          "browser_engine_pause_task");
    BIND(_enqueueTask,        "browser_engine_enqueue_task");
    BIND(_deleteTask,         "browser_engine_delete_task");
#undef BIND

    _runtimeDirectory = [runtimeDirectory copy];
    _loaded = YES;
    return YES;
}

@end
