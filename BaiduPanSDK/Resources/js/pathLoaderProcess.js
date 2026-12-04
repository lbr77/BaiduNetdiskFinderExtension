const koffi = require('koffi');

// 获取传递的路径或路径数组
const libraryPath = process.argv[2];

/**
 * 获取系统参数
 */
function getSystemParamById(id, libraryPath) {
    let utilityLibrary = koffi.load(libraryPath);

    let retStr = '';
    let intPointerParam = [0];
    const getParamFunc = utilityLibrary.func('browser_engine_get_param_by_id',
        'string', ['int32', koffi.inout('int32*')]);
    let ret = getParamFunc(id, intPointerParam);
    if (intPointerParam[0] > 0) {
        retStr = ret;
    }
    return retStr;
}
async function main() {
    // 监听主进程消息
    // 2是APP_PARAM_ID_DEF_DOWNLOAD_DIR，获取默认下载路径
    // 0是APP_PARAM_ID_APP_CACHE_DIR，获取默认应用缓存路径
    // 14是APP_PARAM_ID_REMOTE_DOWNLOAD_DIR，获取远程下载路径
    const result = {
        downloadPath: getSystemParamById(2, libraryPath),
        remoteDownloadPath: getSystemParamById(14, libraryPath),
        recordPath: getSystemParamById(0, libraryPath),
    };
    return {type: 'pathsLoaded', data: result};
}

main().then(({ type, data }) => {
    process.parentPort.postMessage({ type, data });
    process.exit(0); // 正常退出
}).catch(error => {
    process.parentPort.postMessage({ error: error.message });
    process.exit(1); // 异常退出
});