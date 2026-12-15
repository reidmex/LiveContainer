//
//  Dead10ccFix.m
//  LiveContainer
//
//  Created by s s on 2025/5/21.
//
#include <sys/xattr.h>
#include "utils.h"
#include <unistd.h>
#include "./libproc.h"
#include <sys/stat.h>
#include <sys/xattr.h>
#include "./proc_info.h"
#include <fcntl.h>
#include <spawn.h>
#include <dlfcn.h>
@import Foundation;

//extern int _sqlite3_lockstate(const char *path, int pid);

@interface Dead10ccFix : NSObject
@property(nonatomic) BOOL methodInited;
@property(nonatomic) int deboundeToken;
- (void)handleAppDidEnterBackground:(NSNotification *)notification;
- (void)_handleTaskCompletionAndTerminate:(id)arg1;
@end
@interface UIApplication : NSObject
@property (nonatomic, readonly) NSTimeInterval backgroundTimeRemaining;
+ (instancetype)sharedApplication;
- (int)applicationState;
@end

Dead10ccFix* fix = nil;

void initDead10ccFix(void) {

    if(NSUserDefaults.isLiveProcess) {
        fix = [[Dead10ccFix alloc] init];
        [NSNotificationCenter.defaultCenter addObserver:fix selector:@selector(handleAppDidEnterBackground:) name:NSExtensionHostDidEnterBackgroundNotification object:nil];
    } else if (NSUserDefaults.isSharedApp){
        fix = [[Dead10ccFix alloc] init];
        [NSNotificationCenter.defaultCenter addObserver:fix selector:@selector(handleAppDidEnterBackground:) name:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    }
}




@implementation Dead10ccFix

- (void)handleAppDidEnterBackgroundReal {
    NSSet* locks = [self _lock_lockedFilePathsIgnoring:[NSMutableSet set]];
    for(NSString* path in locks) {
        unsigned char value = 0x01;

        setxattr([path UTF8String], "com.apple.runningboard.can-suspend-locked", &value, sizeof(value),0,0);
    }
}

// https://gist.github.com/JJTech0130/07e2458df592faad1d2ba72283a0ca50
- (NSMutableSet *)_lock_lockedFilePathsIgnoring: (NSMutableSet *)ignoring {
    int pid = getpid();
    int pidinfo_size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (pidinfo_size <= 0) {
        // _rbs_process_log with strerr
        return nil;
    }

    void *pidinfo = malloc(pidinfo_size);
    if (!pidinfo) {
        return nil;
    }
    pidinfo_size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, pidinfo, pidinfo_size);
    if (pidinfo_size <= 0) {
        free(pidinfo);
        return nil;
    }

    NSMutableSet *openFilePaths = [NSMutableSet set];

    if (pidinfo_size >= 8) {
        uint64_t count = pidinfo_size / sizeof(struct proc_fdinfo);
        struct proc_fdinfo *fdinfo = (struct proc_fdinfo *)pidinfo;
        
        while (count--) {
            if (fdinfo->proc_fdtype == PROX_FDTYPE_VNODE) {
                struct vnode_fdinfowithpath vnodeinfo;
                //memset(&vnodeinfo, 0, 0x200); // TODO: Why not sizeof(vnodeinfo)?
                int vnodeinfo_size = proc_pidfdinfo(pid, fdinfo->proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeinfo, sizeof(vnodeinfo));
                if (vnodeinfo_size == 0) {
                    // _rbs_process_log with %{public}@ proc_pidfdinfo failed for fd %d with errno %d
                    continue;
                } else if (vnodeinfo_size < sizeof(vnodeinfo)) {
                    // _rbs_process_log with %{public}@ Weird size (%d != %lu) for fd %d
                    continue;
                }

                int64_t pathlen = strlen(vnodeinfo.pvip.vip_path);
                if (pathlen == 0) {
                    // _rbs_process_log with%{public}@ nodeFDInfo.pvip.vip_path is empty for one fd
                    continue;
                }

                NSString *path = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:vnodeinfo.pvip.vip_path length:pathlen];
                if (path == nil) {
                    continue;
                }

                path = [path stringByStandardizingPath];
                [openFilePaths addObject:path];
            }
            fdinfo++;
        }
    }
    free(pidinfo);

    NSMutableSet *lockedFilePaths = [NSMutableSet set];

    for (NSString *path in openFilePaths) {
        char *path_c = (char *)[path UTF8String];
        struct stat statbuf;
        if (stat(path_c, &statbuf) != 0) {
            // _rbs_process_log with %{public}@ Could not stat %{public}@: %{public}s
            NSLog(@"Could not stat %@: %s", path, strerror(errno));
            continue;
        }

        if ((statbuf.st_mode & S_IFMT) != S_IFREG) {
            // _rbs_process_log with %{public}@ Not checking lock on special file: %{public}@
//            NSLog(@"Not checking lock on special file: %@", path);
            continue;
        }

        for (NSString *ignoringPath in ignoring) {
            if ([path hasPrefix:ignoringPath]) {
                // _rbs_process_log with %{public}@: Ignoring file %{public}@ because it is in an allowed path:  %{public}@
//                NSLog(@"Ignoring file %@ because it is in an allowed path: %@", path, ignoringPath);
                continue;
            }
        }

        if ([path hasSuffix:@"-shm"] || [path hasSuffix:@"-wal"] || [path hasSuffix:@"-journal"]) {
            // _rbs_process_log with %{public}@ Ignoring SQLite journal file: %{public}@
//            NSLog(@"Ignoring SQLite journal file: %@", path);
            continue;
        }

        if (getxattr(path_c, "com.apple.runningboard.can-suspend-locked", NULL, 0, 0, 0) == 1) {
            char value;
            getxattr(path_c, "com.apple.runningboard.can-suspend-locked", &value, sizeof(value), 0, 0);
            if (value != 0) {
                // _rbs_process_log with %{public}@ Ignoring file with can-suspend-locked: %{public}@
//                NSLog(@"Ignoring file with can-suspend-locked: %@", path);
                continue;
            }
        }
        int (*_sqlite3_lockstate)(char*, int) = dlsym(RTLD_DEFAULT, "_sqlite3_lockstate");
        int sqlite_lock = _sqlite3_lockstate(path_c, pid);
        if (sqlite_lock == 0) {
            // _rbs_process_log with %{public}@ Ignoring unlocked SQLite database: %{public}@
//            NSLog(@"Ignoring unlocked SQLite database: %@", path);
            continue;
        }

        if (sqlite_lock == 1) {
            // _rbs_process_log with %{public}@ Found locked SQLite database: %{public}@
//            NSLog(@"Found locked SQLite database: %@", path);
            [lockedFilePaths addObject:path];
            
        } else {
            int fd = open(path_c, O_RDONLY | O_NOCTTY);
            if (fd < 0) {
                continue;
            }

            struct flock fl;
            memset(&fl, 0, sizeof(fl));
            fl.l_type = F_WRLCK;
            fl.l_pid = pid;

            int lock = fcntl(fd, F_GETLKPID, &fl);
            close(fd);
            if (lock == -1) {
                continue;
            }

            if ((fl.l_type &~ F_UNLCK) == 1) {
                // _rbs_process_log with %{public}@ Found locked file lock: %{public}@
//                NSLog(@"Found locked file lock: %@", path);
                [lockedFilePaths addObject:path];
            }
        }
    }

    return lockedFilePaths;
}

- (void)handleAppDidEnterBackground:(NSNotification *)notification {
    if(!_methodInited) {
        _methodInited = YES;
        // hack: steal -[UIApplication _handleTaskCompletionAndTerminate:]
        Class class = NSClassFromString(@"UIApplication");
        SEL sel = @selector(_handleTaskCompletionAndTerminate:);
        Method method = class_getInstanceMethod(class, sel);
        class_addMethod(Dead10ccFix.class, sel, method_getImplementation(method), method_getTypeEncoding(method));
    }
    // this will call _UIApplicationCallWhenBackgroundTaskCountReachesZero which calls _terminateWithStatus: when no background tasks are left
    [self _handleTaskCompletionAndTerminate:self];
}

- (void)_terminateWithStatus:(int)status {
    // Fake implementation from UIApplication
//    NSLog(@"[LC] _handleTaskCompletionAndTerminate");
    [self handleAppDidEnterBackgroundReal];
    //    NSLog(@"Backtrace: %@", [NSThread performSelector:@selector(ams_symbolicatedCallStackSymbols)]);
    if([[NSClassFromString(@"UIApplication") sharedApplication] applicationState] != 0) {
        self.deboundeToken += 1;
        int curToken = self.deboundeToken;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if(self.deboundeToken != curToken) {
                return;
            }
            [self _handleTaskCompletionAndTerminate:self];
        });
    }
}

- (BOOL)waitForBackgroundTaskCompletion {
    // Fake implementation from UIApplicationSceneTransitionContext for _handleTaskCompletionAndTerminate:
    return YES;
}

@end


#pragma mark - Background watchdog

// Safety net against runaway background keep-alive (silent audio, location, stray tasks...).
//
// A normally backgrounded iOS process gets suspended within seconds, and a suspended process
// never runs timers. So this timer can only fire while the process is *still running* long after
// it went to the background, i.e. something (LiveContainer's silent-audio / location keep-alive,
// SideStore, a guest app...) is holding it awake: the "battery drained overnight" situation.
//
// We do not try to work out *what* is burning power. We only ask whether there is a good reason
// to keep the process alive: a guest that is really playing audio publishes Now Playing info,
// whereas a pure keep-alive (silent audio / location) does not. If there has been no real
// playback for kLCWatchdogIdleChecksBeforeExit consecutive checks, the process exits silently.
// Apps that must stay alive without Now Playing info (navigation, white noise, ...) can be
// exempted with the per-app "Allow Running in Background" switch.
//
// Set kLCWatchdogEnabled to 0 to turn the whole thing off.
#define kLCWatchdogEnabled 1
static const NSTimeInterval kLCWatchdogIntervalSeconds = 30 * 60; // time between checks while in background
static const NSInteger kLCWatchdogIdleChecksBeforeExit = 2;       // consecutive checks without real playback before exiting

// Whether the guest is genuinely playing media, judged by Now Playing info (set by the player app itself).
// MediaPlayer is loaded lazily so the process does not need to link it. Must be called on the main thread.
static BOOL LCGuestIsPlayingMedia(void) {
    @try {
        Class centerClass = NSClassFromString(@"MPNowPlayingInfoCenter");
        if (!centerClass) {
            dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY);
            centerClass = NSClassFromString(@"MPNowPlayingInfoCenter");
        }
        SEL defaultCenterSel = NSSelectorFromString(@"defaultCenter");
        if (!centerClass || ![centerClass respondsToSelector:defaultCenterSel]) return NO;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id center = [centerClass performSelector:defaultCenterSel];
#pragma clang diagnostic pop
        if (!center) return NO;

        // MPNowPlayingPlaybackStatePlaying == 1
        id state = [center valueForKey:@"playbackState"];
        if ([state isKindOfClass:NSNumber.class] && [state integerValue] == 1) return YES;

        // Apps that only fill nowPlayingInfo: playback rate > 0 means playing.
        NSDictionary *info = [center valueForKey:@"nowPlayingInfo"];
        if ([info isKindOfClass:NSDictionary.class]) {
            id rate = info[@"MPNowPlayingInfoPropertyPlaybackRate"];
            if ([rate isKindOfClass:NSNumber.class] && [rate doubleValue] > 0) return YES;
        }
    } @catch (NSException *e) {
        // Be conservative: if we cannot tell, do not kill anything.
        return YES;
    }
    return NO;
}

static BOOL LCGuestAllowsBackgroundRunning(void) {
    return [NSUserDefaults.guestAppInfo[@"allowBackgroundRunning"] boolValue];
}

@interface LCBackgroundWatchdog : NSObject
@property(nonatomic) BOOL inBackground;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) NSInteger idleChecks;
@end

@implementation LCBackgroundWatchdog

- (void)handleEnterBackground:(NSNotification *)notification {
    if (self.inBackground) return;
    self.inBackground = YES;
    self.idleChecks = 0;
    [self armWithGeneration:++self.generation];
}

- (void)handleEnterForeground:(NSNotification *)notification {
    self.inBackground = NO;
    self.idleChecks = 0;
    self.generation++; // invalidates any pending check
}

- (void)armWithGeneration:(NSUInteger)generation {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLCWatchdogIntervalSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self checkWithGeneration:generation];
    });
}

- (void)checkWithGeneration:(NSUInteger)generation {
    if (!self.inBackground || generation != self.generation) return;

    if (LCGuestAllowsBackgroundRunning() || LCGuestIsPlayingMedia()) {
        // Someone has a legitimate reason to be running in the background: start counting again.
        self.idleChecks = 0;
    } else if (++self.idleChecks >= kLCWatchdogIdleChecksBeforeExit) {
        NSLog(@"[LC] background watchdog: kept alive in background without media playback, exiting to save battery");
        exit(0);
    }
    [self armWithGeneration:generation];
}

@end

static LCBackgroundWatchdog *backgroundWatchdog = nil;

void initBackgroundWatchdog(void) {
#if kLCWatchdogEnabled
    if (backgroundWatchdog) return;
    backgroundWatchdog = [[LCBackgroundWatchdog alloc] init];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    // Plain app (guest runs inside the LiveContainer process) and LiveProcess extension (host lifecycle) variants
    for (NSString *name in @[@"UIApplicationDidEnterBackgroundNotification", NSExtensionHostDidEnterBackgroundNotification]) {
        [center addObserver:backgroundWatchdog selector:@selector(handleEnterBackground:) name:name object:nil];
    }
    for (NSString *name in @[@"UIApplicationWillEnterForegroundNotification", @"UIApplicationDidBecomeActiveNotification",
                             NSExtensionHostWillEnterForegroundNotification, NSExtensionHostDidBecomeActiveNotification]) {
        [center addObserver:backgroundWatchdog selector:@selector(handleEnterForeground:) name:name object:nil];
    }
#endif
}
