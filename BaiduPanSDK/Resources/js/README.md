# JS binding bundle

Official-client FFI layer, extracted for consumers who drive the engine from
JavaScript (Electron, Node with koffi, Bun FFI) instead of the ObjC wrapper.

- `engine-bindings.json` — all 320 `browser_engine_*` function signatures +
  129 callback prototypes, exactly as the official client declares them to
  koffi in `core.asar/main.js`. Types use koffi FFI syntax:
  `s().pointer(X)` = pointer to a function registered with prototype X,
  `s().inout("int64*")` = output parameter.
- `pathLoaderProcess.js` — verbatim official example of calling the engine
  through koffi (`koffi.load(libPath)` + `.func(...)`), used by the official
  Electron app to read path params in a utility process.

## Usage sketch (Node + koffi)

```js
const koffi = require('koffi');
const bindings = require('./engine-bindings.json');

const lib = koffi.load('<BaiduPanRuntime.bundle>/Contents/Resources/Runtime/libbrowserengine.dylib');

// register callback prototypes first
const logProto = koffi.proto('browserEngineInternalLogCallback', 'void', ['uint32', 'string']);
const evProto  = koffi.proto('browserEngineCommonEventCallback', 'void', ['int32', 'string', 'int32']);
const logCb = koffi.register((level, msg) => {}, 'browserEngineInternalLogCallback *');
const evCb  = koffi.register((type, data, len) => {}, 'browserEngineCommonEventCallback *');

const globalInit = lib.func('browser_engine_global_init', 'uint32',
    [koffi.pointer(logProto), koffi.pointer(evProto), 'string']);
console.log('init ret', globalInit(logCb, evCb, 'my-app'));
```

## Proven call order quirks (verified against the live engine)

1. `browser_engine_fetch_file_list(cid, dirPath, startIdx, pageCount, sortType, isSortDesc, int64* cookie, cb)` — **cid first, dirPath second**; swapping them returns error 11.
2. `browser_engine_download_self_files(cid, jsonArray)` — jsonArray:
   `[{"md5","size":int,"server_path","is_dir":0,"local_path":"/dst/dir"}]`.
3. `browser_engine_get_setting(false, 'local_info', 'userInfo', int32*)` → base64 ciphertext;
   `browser_engine_decrypt(ciphertext, int32*)` → plaintext login JSON incl. `sign_key`.
4. `browser_engine_global_init` tolerates any cmdline string. `set_param_by_id(0, dir)`
   before init redirects the cache dir; omitting it reuses the official client's store.
5. Keep references to every registered koffi callback for the process lifetime.
6. Call `browser_engine_electron_begin_uninit()` then `browser_engine_global_uninit(exitCb)`
   before process exit; the engine's thread teardown crashes otherwise — and even then,
   exit() promptly after uninit returns.
