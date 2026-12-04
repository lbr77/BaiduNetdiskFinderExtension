//
//  bdptest.m — end-to-end smoke test for BaiduPan.xcframework
//
//  Flow: init engine → load credentials from official store → login →
//  list "/" → pick a small file → download it → verify bytes on disk.
//
//  Usage: bdptest <runtimeDir> [dstDir]
//

#import <Foundation/Foundation.h>
#import <BaiduPan/BaiduPan.h>
#import <unistd.h>

static dispatch_semaphore_t sema;
static void done(void) { dispatch_semaphore_signal(sema); }

@interface TestDelegate : NSObject <BDPDownloadDelegate>
@end
@implementation TestDelegate
- (void)downloadEventRawJSON:(NSString *)json phase:(NSString *)phase {
    NSLog(@"[dl-%@] %@", phase, [json substringToIndex:MIN(json.length, 300)]);
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: bdptest <runtimeDir> [dstDir]\n");
            return 2;
        }
        NSString *runtime = @(argv[1]);
        NSString *dst = argc > 2 ? @(argv[2]) : @"/tmp/bdp_test_dl";
        [[NSFileManager defaultManager] createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];

        sema = dispatch_semaphore_create(0);
        BDPClient *client = [BDPClient sharedClient];
        TestDelegate *delegate = [[TestDelegate alloc] init];
        client.downloadDelegate = delegate;

        __block int failures = 0;
        __block NSString *pickedPath = nil;
        __block long long pickedSize = 0;
        __block NSString *pickedMd5 = nil;

        void (^chain)(void) = ^{
            [client listDirectory:@"/" cid:@"0" startIndex:0 pageCount:50 sortType:2 isSortDesc:YES
                       completion:^(NSArray<BDPFileItem *> *items, BOOL hasNext, NSError *error) {
                if (error) { NSLog(@"FAIL list: %@", error); failures++; done(); return; }
                NSLog(@"list /: %lu items, hasNext=%d", (unsigned long)items.count, hasNext);
                for (BDPFileItem *it in [items subarrayWithRange:NSMakeRange(0, MIN(items.count, 5u))]) {
                    NSLog(@"  %@", it);
                }
                // pick smallest non-tiny regular file
                BDPFileItem *best = nil;
                for (BDPFileItem *it in items) {
                    if (!it.isDir && it.size > 1000 && it.size < 30*1024*1024) {
                        if (!best || it.size < best.size) best = it;
                    }
                }
                if (!best) { NSLog(@"FAIL: no suitable small file in /"); failures++; done(); return; }
                pickedPath = best.serverPath; pickedSize = best.size; pickedMd5 = best.md5;
                NSLog(@"downloading %@ (%lld bytes) → %@", pickedPath, pickedSize, dst);

                BDPDownloadRequest *req = [[BDPDownloadRequest alloc] initWithServerPath:pickedPath localDirectory:dst];
                req.size = pickedSize; req.md5 = pickedMd5;
                [client enqueueDownloads:@[req] cid:@"0" completion:^(NSError *error) {
                    if (error) { NSLog(@"FAIL enqueue: %@", error); failures++; done(); return; }
                    NSLog(@"enqueued OK");
                    done();
                }];
            }];
        };

        [client initializeEngineWithRuntimeDirectory:runtime dataDirectory:nil completion:^(NSError *error) {
            if (error) { NSLog(@"FAIL init: %@", error); failures++; done(); return; }
            NSLog(@"engine init OK, version %@", client.engineVersion);

            [client loadLoginStateFromOfficialStoreWithCompletion:^(BDPLoginState *state, NSError *error) {
                if (error) { NSLog(@"FAIL loadLoginState: %@", error); failures++; done(); return; }
                NSLog(@"loaded credentials for uk=%lld vip=%ld", state.uk, (long)state.vipFlag);
                [client setLoginState:state completion:^(NSError *error) {
                    if (error) { NSLog(@"FAIL login: %@", error); failures++; done(); return; }
                    NSLog(@"login OK");
                    // quota arrives async; meanwhile start the chain
                    chain();
                }];
            }];
        }];

        // wait for enqueue then poll the output file for up to 60s
        dispatch_time_t timeout = dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC);
        if (dispatch_semaphore_wait(sema, timeout) != 0) {
            NSLog(@"FAIL: timeout in setup chain");
            failures++;
        }

        if (failures == 0 && pickedPath) {
            NSString *expected = [dst stringByAppendingPathComponent:pickedPath.lastPathComponent];
            for (int i = 0; i < 60; i++) {
                NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:expected error:nil];
                if ([attrs[NSFileSize] longLongValue] == pickedSize) {
                    NSLog(@"SUCCESS: %@ fully downloaded (%lld bytes)", expected, pickedSize);
                    break;
                }
                if (i == 59) { NSLog(@"FAIL: download incomplete after 60s (size=%@)", attrs[NSFileSize]); failures++; }
                [NSThread sleepForTimeInterval:1.0];
            }
        }

        // REST + Upload ops smoke: create dir -> upload file -> rename -> delete
        if (failures == 0) {
            NSString *scratchDir = @"/bdp-sdk-test-scratch";
            NSString *tmpFile = @"/tmp/bdp_sdk_upload_test.txt";
            [@"BaiduPan XCFramework upload test\n" writeToFile:tmpFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
            dispatch_semaphore_t s2 = dispatch_semaphore_create(0);
            [client createDirectoryAtPath:scratchDir completion:^(BDPFileItem *dirItem, NSError *error) {
                if (error) { NSLog(@"FAIL createDir %@: %@", scratchDir, error); failures++; dispatch_semaphore_signal(s2); return; }
                NSLog(@"createDirectoryAtPath OK: fsId=%@", dirItem.fsId);
                [client uploadFileAtURL:[NSURL fileURLWithPath:tmpFile] toDirectory:scratchDir filename:@"hello.txt" progress:nil completion:^(BDPFileItem *upItem, NSError *upErr) {
                    if (upErr) { NSLog(@"FAIL upload: %@", upErr); failures++; dispatch_semaphore_signal(s2); return; }
                    NSLog(@"uploadFileAtURL OK: fsId=%@ path=%@ size=%lld", upItem.fsId, upItem.serverPath, upItem.size);
                    [client renameFileAtPath:upItem.serverPath newName:@"hello2.txt" completion:^(NSError *renErr) {
                        if (renErr) { NSLog(@"FAIL rename: %@", renErr); failures++; }
                        else NSLog(@"renameFileAtPath OK");
                        [client deleteFilesAtPaths:@[scratchDir] completion:^(NSError *delErr) {
                            if (delErr) { NSLog(@"FAIL delete: %@", delErr); failures++; }
                            else NSLog(@"deleteFilesAtPaths OK");
                            dispatch_semaphore_signal(s2);
                        }];
                    }];
                }];
            }];
            if (dispatch_semaphore_wait(s2, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) != 0) {
                NSLog(@"FAIL: timeout in REST/upload ops");
                failures++;
            }
            [[NSFileManager defaultManager] removeItemAtPath:tmpFile error:nil];
        }

        [client fetchQuotaWithCompletion:^(long long total, long long used, NSError *error) {
            if (!error) NSLog(@"quota: used %.1f GB / %.1f GB", used/1e9, total/1e9);
        }];

        NSLog(@"shutdown…");
        [client shutdownEngine];
        NSLog(failures ? @"RESULT: FAILURES=%d" : @"RESULT: ALL PASS", failures);
        _exit(failures ? 1 : 0);
    }
}
