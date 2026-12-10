#import "LCSharedUtils.h"
#import <Security/Security.h>
#import "FoundationPrivate.h"
#import "UIKitPrivate.h"
#import "utils.h"
@import MachO;

extern NSUserDefaults *lcUserDefaults;
extern NSString *lcAppUrlScheme;
extern NSBundle *lcMainBundle;

NSString* FBSOpenApplicationOptionKeyActivateAsClassic = @"__ActivateAsClassic";
NSString* FBSOpenApplicationOptionKeyPayloadURL = @"__PayloadURL";

// LiveStore (P8-021): certificate keychain access-group contract,
// mirrored in Core/KeychainAccessGroups.swift. The canonical group
// <TEAM>.com.livestore.app is entitled in BOTH the host app and the
// LiveProcess appex, and the guest SecItem redirect (shared /
// shared.N) never points at it. Reads query the canonical group
// explicitly and never search other groups; only when the team ID
// is unknown (unsigned build) is the group nil and the query
// carries no group key.
static NSString *LCCertificateCanonicalGroup(void) {
    NSString *teamID = [LCSharedUtils teamIdentifier];
    if (!teamID) {
        return nil;
    }
    return [teamID stringByAppendingString:@".com.livestore.app"];
}

static NSData *LCCopyKeychainItemData(NSString *service, NSString *accessGroup) {
    NSMutableDictionary *query = [@{
        (__bridge NSString *)kSecClass: (__bridge NSString *)kSecClassGenericPassword,
        (__bridge NSString *)kSecAttrService: service,
        (__bridge NSString *)kSecReturnData: (__bridge NSNumber *)kCFBooleanTrue,
        (__bridge NSString *)kSecMatchLimit: (__bridge NSString *)kSecMatchLimitOne,
    } mutableCopy];
    if (accessGroup) {
        query[(__bridge NSString *)kSecAttrAccessGroup] = accessGroup;
    }
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) {
        return nil;
    }
    return (__bridge_transfer NSData *)result;
}

// Attributes-only probe scoped to the canonical group: returns the
// item's actual access group, or @"" when the item exists but the
// group is unreadable, or nil when no item is readable there. Never
// reads the secret value.
static NSString *LCKeychainItemAccessGroup(NSString *service) {
    NSMutableDictionary *query = [@{
        (__bridge NSString *)kSecClass: (__bridge NSString *)kSecClassGenericPassword,
        (__bridge NSString *)kSecAttrService: service,
        (__bridge NSString *)kSecReturnAttributes: (__bridge NSNumber *)kCFBooleanTrue,
        (__bridge NSString *)kSecMatchLimit: (__bridge NSString *)kSecMatchLimitOne,
    } mutableCopy];
    NSString *canonical = LCCertificateCanonicalGroup();
    if (canonical) {
        query[(__bridge NSString *)kSecAttrAccessGroup] = canonical;
    }
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) {
        return nil;
    }
    NSDictionary *attributes = (__bridge_transfer NSDictionary *)result;
    NSString *group = attributes[(__bridge NSString *)kSecAttrAccessGroup];
    return group ?: @"";
}

@implementation LCSharedUtils

+ (NSString*) teamIdentifier {
    static NSString* ans = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#if !TARGET_OS_SIMULATOR
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        CFErrorRef error = NULL;
        CFTypeRef cfans = SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.developer.team-identifier"), &error);
        if(cfans && CFGetTypeID(cfans) == CFStringGetTypeID()) {
            ans = (__bridge NSString*)cfans;
        }
        CFRelease(taskSelf);
#endif
        if(!ans) {
            // the above seems not to work if the device is jailbroken by Palera1n, so we use the public api one as backup
            // https://stackoverflow.com/a/11841898
            NSString *tempAccountName = @"bundleSeedID";
            NSDictionary *query = @{
                (__bridge NSString *)kSecClass : (__bridge NSString *)kSecClassGenericPassword,
                (__bridge NSString *)kSecAttrAccount : tempAccountName,
                (__bridge NSString *)kSecAttrService : @"",
                (__bridge NSString *)kSecReturnAttributes: (__bridge NSNumber *)kCFBooleanTrue,
            };
            CFDictionaryRef result = nil;
            OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
            if (status == errSecItemNotFound)
                status = SecItemAdd((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
            if (status == errSecSuccess) {
                status = SecItemDelete((__bridge CFDictionaryRef)query); // remove temp item
                NSDictionary *dict = (__bridge_transfer NSDictionary *)result;
                NSString *accessGroup = dict[(__bridge NSString *)kSecAttrAccessGroup];
                NSArray *components = [accessGroup componentsSeparatedByString:@"."];
                NSString *bundleSeedID = [[components objectEnumerator] nextObject];
                ans = bundleSeedID;
            }
        }
    });
    return ans;
}

+ (NSString *)selectAppGroupIDWithBase:(NSString *)base
                              entitled:(NSArray<NSString *> *)entitled
                        candidatePaths:(NSDictionary<NSString *, NSString *> *)candidatePaths
                        markerGroupIDs:(NSSet<NSString *> *)markerGroupIDs {
    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    for (NSString *group in entitled) {
        if (([group isEqualToString:base] ||
             [group hasPrefix:[base stringByAppendingString:@"."]]) &&
            ![ordered containsObject:group]) {
            [ordered addObject:group];
        }
    }
    NSArray<NSString *> *entitledGroups = [ordered copy];
    for (NSString *group in [candidatePaths.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (![ordered containsObject:group]) {
            [ordered addObject:group];
        }
    }
    // The container that actually holds the guest root wins:
    // an entitled-but-empty container (appex signed with a
    // different form of the group than the host) must not
    // shadow the container the host installed guests into.
    for (NSString *group in ordered) {
        if (candidatePaths[group] && [markerGroupIDs containsObject:group]) {
            return group;
        }
    }
    for (NSString *group in entitledGroups) {
        if (candidatePaths[group]) {
            return group;
        }
    }
    if (entitledGroups.count > 0) {
        return entitledGroups.firstObject;
    }
    for (NSString *group in ordered) {
        if (candidatePaths[group]) {
            return group;
        }
    }
    return base;
}

+ (NSString *)appGroupID {
    static dispatch_once_t once;
    static NSString *appGroupID = @"Unknown";
    dispatch_once(&once, ^{
        // LiveStore: own app group, separated from the old
        // LiveContainer/SideStore groups. The bare form matches
        // the Release entitlements; after a sideload resign the
        // real group is the team-suffixed form. Resolution
        // mirrors the Swift side (Configuration
        // .resolveAppGroupIdentifier): the running process's
        // own entitlements are authoritative, and a container
        // URL alone proves nothing (it is non-nil even for a
        // group this process cannot use). The old logic here
        // picked the first candidate with a non-nil container
        // URL (after an "Apps" marker check this app never
        // creates -- guests live in LiveStore/Applications),
        // which in the LiveProcess appex can select an empty
        // bare-form container while the host process selects
        // the suffixed one: classic launch then finds the
        // shared guest, multitask launch reports the bundle
        // missing. Marker = the LiveStore guest root itself.
        NSString *base = @"group.com.nicsrvdev.livestore";
        NSString *teamID = [self teamIdentifier];
        NSMutableArray<NSString *> *candidates = [NSMutableArray arrayWithObject:base];
        if (teamID) {
            // stringByAppendingPathExtension: throws on a nil
            // argument; only build the suffixed candidate when
            // a team ID exists (unsigned simulator build).
            [candidates addObject:[base stringByAppendingPathExtension:teamID]];
        }
        NSArray<NSString *> *entitled = @[];
        CFErrorRef error = NULL;
        void *taskSelf = SecTaskCreateFromSelf(NULL);
        CFTypeRef value = taskSelf
            ? SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.security.application-groups"), &error)
            : NULL;
        if (taskSelf) CFRelease(taskSelf);
        if (value) {
            entitled = (__bridge_transfer NSArray<NSString *> *)value;
            for (NSString *group in entitled) {
                if (![candidates containsObject:group]) {
                    [candidates addObject:group];
                }
            }
        }
        NSString *cached = [lcUserDefaults objectForKey:@"LCAppGroupID"];
        if (cached && ![candidates containsObject:cached]) {
            [candidates addObject:cached];
        }
        NSMutableDictionary<NSString *, NSString *> *candidatePaths = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *markerGroupIDs = [NSMutableSet set];
        for (NSString *group in candidates) {
            NSURL *path = [NSFileManager.defaultManager
                containerURLForSecurityApplicationGroupIdentifier:group];
            if (!path) {
                continue;
            }
            candidatePaths[group] = path.path;
            NSString *guestRoot = [path.path
                stringByAppendingPathComponent:@"LiveStore/Applications"];
            NSString *legacyRoot = [path.path
                stringByAppendingPathComponent:@"Apps"];
            if ([NSFileManager.defaultManager fileExistsAtPath:guestRoot] ||
                [NSFileManager.defaultManager fileExistsAtPath:legacyRoot]) {
                [markerGroupIDs addObject:group];
            }
        }
        appGroupID = [self selectAppGroupIDWithBase:base
                                           entitled:entitled
                                     candidatePaths:candidatePaths
                                     markerGroupIDs:markerGroupIDs];
        NSLog(@"[LCSharedUtils] appGroupID=%@ entitled=%@ markers=%@",
              appGroupID, entitled, markerGroupIDs.allObjects);
    });
    return appGroupID;
}

+ (NSURL*) appGroupPath {
    static NSURL *appGroupPath = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
    });
    return appGroupPath;
}

+ (NSString *)certificatePassword {
    // LiveStore (D-10): the password lives only in the unified Keychain
    // store (service com.livestore.certificate-passwords, one item per
    // certificate serial — see KeychainCertificateStore). It is NEVER
    // read from UserDefaults, and the plaintext LCUtils helpers are not
    // vendored at all. Every caller in the launch core only tests
    // presence ("is a JITLess certificate configured?"), so returning
    // the first stored password is exact in the normal single-cert
    // case and sufficient for the presence check otherwise.
    //
    // P8-021: a successful read is cached for the process lifetime.
    // Once the guest SecItem hooks are installed they redirect every
    // SecItem query to the guest's shared group (and block the
    // host-private services outright), so a later uncached read in
    // the same process — e.g. the hookDlopen decision after
    // SecItemGuestHooksInit — would falsely report "no certificate".
    // The pre-hook warm-up call in LCRunGuestExtension primes this.
    // A nil result is never cached: importing a certificate later in
    // the same process must be seen.
    static NSString *cached = nil;
    if (cached) {
        return cached;
    }
    // Canonical group only: items in any other group do not count.
    NSData *data = LCCopyKeychainItemData(
        @"com.livestore.certificate-passwords", LCCertificateCanonicalGroup());
    if (data) {
        cached = [[NSString alloc] initWithData:data
                                       encoding:NSUTF8StringEncoding] ?: @"";
        return cached;
    }
    if (LCKeychainItemAccessGroup(@"com.livestore.certificates")) {
        // Password item missing but a certificate item is present:
        // JITLess counts as configured (guest may launch); the
        // signing layer surfaces the missing password with its own
        // error instead of this gate claiming nothing was imported.
        // Empty string is the presence sentinel — callers only test
        // nil-ness, and an empty-password certificate reads the same.
        cached = @"";
        return cached;
    }
    return nil;
}

+ (BOOL)certificatePasswordItemReadable {
    return LCKeychainItemAccessGroup(
        @"com.livestore.certificate-passwords") != nil;
}

+ (NSDictionary *)certificateKeychainDiagnostics {
    // P8-021: backend state for the JITLess diagnose page. Reports
    // only whether the items are readable and which group the
    // password item lives in — never any secret value.
    NSString *passwordGroup = LCKeychainItemAccessGroup(
        @"com.livestore.certificate-passwords");
    NSString *certificateGroup = LCKeychainItemAccessGroup(
        @"com.livestore.certificates");
    NSString *canonical = LCCertificateCanonicalGroup();
    return @{
        @"passwordItemReadable": @(passwordGroup != nil),
        @"certificateItemReadable": @(certificateGroup != nil),
        @"passwordItemAccessGroup": passwordGroup ?: [NSNull null],
        @"canonicalAccessGroup": canonical ?: [NSNull null],
        @"passwordItemInCanonicalGroup":
            @(passwordGroup && canonical &&
              [passwordGroup isEqualToString:canonical]),
    };
}

+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode {
    void (^completionHandler)(BOOL) = ^(BOOL success) {
        // syscall(SYS_ptrace, PT_DENY_ATTACH, 0, 0, 0);
        // LiveStore: raw arm64 syscall (deny debugger attach before the
        // process kills itself below). Base never compiles this file for
        // the x86_64 simulator slice; the refactor CI does, where the
        // arm64 asm does not assemble. On non-arm64 the deny-attach is
        // skipped — the raise(SIGKILL) right after still kills the
        // process, and this path never runs on the simulator anyway
        // (it needs a TrollStore install with no certificate).
#if defined(__arm64__) || defined(__aarch64__)
        __asm__ __volatile__ (
                              "mov x0, #31\n"
                              "mov x16, #26\n"
                              "svc #0x80"
                              );
#endif
        raise(SIGKILL);
    };
    
    if (!self.certificatePassword) {
        NSString *urlScheme = nil;
        NSString *tsPath = [NSString stringWithFormat:@"%@/../_TrollStore", NSBundle.mainBundle.bundlePath];
        if (!access(tsPath.UTF8String, F_OK)) {
            urlScheme = @"apple-magnifier://enable-jit?bundle-id=%@";
        }
        
        if(urlScheme) {
            NSURL *launchURL = [NSURL URLWithString:[NSString stringWithFormat:urlScheme, NSBundle.mainBundle.bundleIdentifier]];
            UIApplication *application = [NSClassFromString(@"UIApplication") sharedApplication];
            [application openURL:launchURL options:@{} completionHandler:completionHandler];
            return YES;
        }
    }

    int tries = 2;
    _LSOpenConfiguration *configuration = [[PrivClass(_LSOpenConfiguration) alloc] init];
    if(classicMode) {
        NSMutableDictionary* dict = [NSMutableDictionary new];
        dict[FBSOpenApplicationOptionKeyActivateAsClassic] = @(classicMode);
        configuration.frontBoardOptions = dict;
    }
    LSApplicationWorkspace* workspace = [PrivClass(LSApplicationWorkspace) defaultWorkspace];
    
    for (int i = 0; i < tries; i++) {
        [workspace openApplicationWithBundleIdentifier:NSUserDefaults.lcMainBundle.bundleIdentifier
                                         configuration:configuration
                                     completionHandler:^(BOOL success, NSError* error) {
            completionHandler(success);
        }];
    }
    return YES;
}

+ (BOOL)launchToGuestAppWithURL:(NSURL *)url {
    NSURLComponents* components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if(![components.host isEqualToString:@"livestore-launch"]) return NO;

    NSString* launchBundleId = nil;
    NSString* openUrl = nil;
    NSString* containerFolderName = nil;
    for (NSURLQueryItem* queryItem in components.queryItems) {
        if ([queryItem.name isEqualToString:@"bundle-name"]) {
            launchBundleId = queryItem.value;
        } else if ([queryItem.name isEqualToString:@"open-url"]){
            NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:queryItem.value options:0];
            openUrl = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
        } else if ([queryItem.name isEqualToString:@"container-folder-name"]) {
            containerFolderName = queryItem.value;
        }
    }
    if(launchBundleId) {
        if (openUrl) {
            [lcUserDefaults setObject:openUrl forKey:@"launchAppUrlScheme"];
        }
        
        // Attempt to restart LiveContainer with the selected guest app
        [lcUserDefaults setObject:launchBundleId forKey:@"selected"];
        [lcUserDefaults setObject:containerFolderName forKey:@"selectedContainer"];
        bool isSharedApp = false;
        NSBundle *appBundle = [self findBundleWithBundleId:launchBundleId isSharedAppOut:&isSharedApp];
        NSDictionary *appInfo = [NSDictionary dictionaryWithContentsOfFile:
            [appBundle.bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
        NSUInteger classicMode = [appInfo[@"classicMode"] boolValue]
            ? [appInfo[@"LCClassicModeCache"][@"defaultClassicMode"] unsignedIntegerValue]
            : 0;
        return [self launchToGuestAppWithClassicMode:classicMode];
    }
    
    return NO;
}

+ (void)setWebPageUrlForNextLaunch:(NSString*) urlString {
    [lcUserDefaults setObject:urlString forKey:@"webPageToOpen"];
}

+ (NSURL*)containerLockPath {
    static dispatch_once_t once;
    static NSURL *infoPath;
    
    dispatch_once(&once, ^{
        infoPath = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveStore/containerLock.plist"];
    });
    return infoPath;
}

+ (BOOL)isLCSchemeInUse:(NSString*)lc {
    NSURL* infoPath = [self containerLockPath];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        return NO;
    }
    
    NSNumber* num57 = info[lc];
    if(![num57 isKindOfClass:NSNumber.class]) {
        return NO;
    }
    
    uint64_t val57 = [num57 longLongValue];
    audit_token_t token;
    token.val[5] = val57 >> 32;
    token.val[7] = val57 & 0xffffffff;
    
    errno = 0;
    csops_audittoken(token.val[5], 0, NULL, 0, &token);
    return errno != ESRCH;
}

+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName {
    NSURL* infoPath = [self containerLockPath];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        return nil;
    }
    
    NSDictionary* appUsageInfo = info[folderName];
    if (!appUsageInfo) {
        return nil;
    }
    uint64_t val57 = [appUsageInfo[@"auditToken57"] longLongValue];
    audit_token_t token;
    token.val[5] = val57 >> 32;
    token.val[7] = val57 & 0xffffffff;
    
    errno = 0;
    csops_audittoken(token.val[5], 0, NULL, 0, &token);
    return errno==ESRCH ? nil : appUsageInfo[@"runningLC"];
}

// lc can be something like livestore or livestore2.liveprocess, such that one LiveStore can jump to another LiveStore hosting the multitask app when user presses run while it's running
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57 {
    NSURL* infoPath = [self containerLockPath];
    
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        info = [NSMutableDictionary new];
    }
    
    if(val57 == 0) {
        audit_token_t token;
        mach_msg_type_number_t size = TASK_AUDIT_TOKEN_COUNT;
        
        kern_return_t kr = task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &size);
        if (kr != KERN_SUCCESS) {
            NSLog(@"Error getting task audit_token");
        }
        val57 = token.val[7] | ((uint64_t)token.val[5] << 32);
    }
    info[folderName] = @{
        @"runningLC": lc,
        @"auditToken57": @(val57)
    };
    
    info[lc] = @(val57);

    [info writeBinToFile:infoPath.path atomically:YES];
}

// move app data to private folder to prevent 0xdead10cc https://forums.developer.apple.com/forums/thread/126438
// This method is here for backward compatability, 0xdead10cc is already resolved.
+ (void)moveSharedAppFolderBack {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *libraryPathUrl = [fm URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask]
        .lastObject;
    NSURL *docPathUrl = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask]
        .lastObject;
    NSURL *appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveStore"];
    
    NSError *error;
    NSString *sharedAppDataFolderPath = [libraryPathUrl.path stringByAppendingPathComponent:@"SharedDocuments"];
    if(![fm fileExistsAtPath:sharedAppDataFolderPath]){
        return;
    }
    // move all apps in shared folder back
    NSArray<NSString *> * sharedDataFoldersToMove = [fm contentsOfDirectoryAtPath:sharedAppDataFolderPath error:&error];
    
    // something went wrong with app group
    if(!appGroupFolder && sharedDataFoldersToMove.count > 0) {
        [lcUserDefaults setObject:@"LiveStore was unable to move the data of shared app back because LiveStore cannot access app group. Please check JITLess diagnose page in LiveStore settings for more information." forKey:@"error"];
        return;
    }
    
    for(int i = 0; i < [sharedDataFoldersToMove count]; ++i) {
        NSString* destPath = [appGroupFolder.path stringByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", sharedDataFoldersToMove[i]]];
        if([fm fileExistsAtPath:destPath]) {
            [fm
             moveItemAtPath:[sharedAppDataFolderPath stringByAppendingPathComponent:sharedDataFoldersToMove[i]]
             toPath:[docPathUrl.path stringByAppendingPathComponent:[NSString stringWithFormat:@"FOLDER_EXISTS_AT_APP_GROUP_%@", sharedDataFoldersToMove[i]]]
             error:&error
            ];
            
        } else {
            [fm
             moveItemAtPath:[sharedAppDataFolderPath stringByAppendingPathComponent:sharedDataFoldersToMove[i]]
             toPath:destPath
             error:&error
            ];
        }
    }
    
}

+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut {
    // Multitask handoff carries the absolute bundle path the
    // host resolved (see AppSceneViewController): use it
    // as-is instead of re-deriving a root in this process,
    // whose app-group/home resolution can differ from the
    // host's. Shared = under a LiveStore/Applications root.
    if ([bundleId hasPrefix:@"/"]) {
        if ([NSFileManager.defaultManager fileExistsAtPath:bundleId]) {
            *isSharedAppOut = [bundleId.stringByDeletingLastPathComponent.lastPathComponent
                isEqualToString:@"Applications"] &&
                [bundleId.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.lastPathComponent
                    isEqualToString:@"LiveStore"];
            return [[NSBundle alloc] initWithPath:bundleId];
        }
        return nil;
    }
    NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
    
    NSURL *appGroupFolder = nil;
    
    NSString *bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", docPath, bundleId];
    NSBundle *appBundle;
    if([NSFileManager.defaultManager fileExistsAtPath:bundlePath]) {
        appBundle = [[NSBundle alloc] initWithPath:bundlePath];
    }

    // not found locally, let's look for the app in shared folder
    if (!appBundle) {
        appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveStore"];
        
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, bundleId];
        if([NSFileManager.defaultManager fileExistsAtPath:bundlePath]) {
            appBundle = [[NSBundle alloc] initWithPath:bundlePath];
        }
        if(appBundle) {
            *isSharedAppOut = true;
        }
    } else {
        *isSharedAppOut = false;
    }
    return appBundle;
}

// This method is here for backward compatability, preferences is direcrly saved to app's preference folder.
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID {
    NSFileManager* fm = [[NSFileManager alloc] init];
    NSError* error1;
    
    NSDictionary* preferences = [lcUserDefaults objectForKey:dataUUID];
    if(!preferences) {
        return;
    }
    
    [fm createDirectoryAtPath:plistLocationTo withIntermediateDirectories:YES attributes:@{} error:&error1];
    for(NSString* identifier in preferences) {
        NSDictionary* preference = preferences[identifier];
        NSString *itemPath = [plistLocationTo stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.plist", identifier]];
        if([preference count] == 0) {
            // Attempt to delete the file
            [fm removeItemAtPath:itemPath error:&error1];
            continue;
        }
        [preference writeToFile:itemPath atomically:YES];
    }
    [lcUserDefaults removeObjectForKey:dataUUID];
}

+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId {
    // Find the app's default container. Absolute bundle paths
    // (multitask handoff) read in place; relative names probe
    // the private root first, then the shared root, matching
    // invokeAppMain's order (this used to probe shared only).
    if ([bundleId hasPrefix:@"/"]) {
        NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfFile:
            [bundleId stringByAppendingPathComponent:@"LCAppInfo.plist"]];
        return infoDict[@"LCDataUUID"];
    }
    NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
    NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfFile:
        [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", docPath, bundleId]];
    if (!infoDict) {
        NSURL* appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveStore"];
        infoDict = [NSDictionary dictionaryWithContentsOfFile:
            [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", appGroupFolder.path, bundleId]];
    }
    return infoDict[@"LCDataUUID"];
}

+ (BOOL)multitaskDlopenHookEnabledWithCertificate:(BOOL)hasCertificate
                                    isLiveProcess:(BOOL)isLiveProcess
                                      isSideStore:(BOOL)isSideStore {
    // No shared/private distinction: see the header note. The
    // hook's mmap replacement returns the first mmap untouched
    // unless it failed with PROT_EXEC, so an entitled shared
    // guest loads exactly as before; a shared guest whose
    // group this appex is not entitled to (bookmark-only file
    // access, no executable mmap) gets the rename-to-appex-
    // Documents retry that private guests already relied on.
    return !isSideStore && hasCertificate && isLiveProcess;
}

+ (NSArray<NSString *> *)entitledAppGroupIdentifiers {
    CFErrorRef error = NULL;
    void *taskSelf = SecTaskCreateFromSelf(NULL);
    CFTypeRef value = taskSelf
        ? SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.security.application-groups"), &error)
        : NULL;
    if (taskSelf) CFRelease(taskSelf);
    if (!value) {
        return @[];
    }
    id groups = (__bridge_transfer id)value;
    return [groups isKindOfClass:NSArray.class] ? groups : @[];
}

+ (NSString *)guestLaunchErrorKindForRawMessage:(NSString *)rawMessage {
    NSString *raw = rawMessage ?: @"";
    if ([raw containsString:@"sandbox blocked mmap"] ||
        [raw containsString:@"file system sandbox blocked"]) {
        return @"runtime.error.multitask.sandboxMmap";
    }
    if ([raw containsString:@"App bundle not found"] ||
        [raw containsString:@"LCAppInfo.plist"]) {
        return @"runtime.error.multitask.bundleNotFound";
    }
    if ([raw containsString:@"dlopen"]) {
        return @"runtime.error.multitask.dlopenFailed";
    }
    return @"runtime.error.multitask.generic";
}

+ (NSString *)readableGuestLaunchErrorMessage:(NSString *)rawMessage {
    NSString *raw = [rawMessage stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    NSString *kind = [self guestLaunchErrorKindForRawMessage:raw];
    // Short errors that match no known failure shape are
    // already readable; show them verbatim instead of hiding
    // the only information the user has.
    if ([kind isEqualToString:@"runtime.error.multitask.generic"] &&
        raw.length > 0 && raw.length <= 120) {
        return raw;
    }
    // Fallbacks are the zh-Hans copy; once the keys land in
    // Localizable.xcstrings the table wins per language. The
    // raw error is never embedded here -- callers keep it for
    // the copy button so a report still carries the original.
    NSDictionary<NSString *, NSString *> *fallbacks = @{
        @"runtime.error.multitask.sandboxMmap":
            @"多任务启动被系统沙盒拦截，客人可执行文件未能加载。下一步：先用单任务启动一次确认客人本身正常；若多任务仍失败，点「复制」把错误原文发给开发者排查。",
        @"runtime.error.multitask.bundleNotFound":
            @"未找到客人应用包。下一步：确认客人没有被移动或删除，或重新导入客人后再试；仍失败时点「复制」把错误原文发给开发者排查。",
        @"runtime.error.multitask.dlopenFailed":
            @"客人可执行文件加载失败。下一步：先用单任务启动一次，或对客人重新签名后再试；仍失败时点「复制」把错误原文发给开发者排查。",
        @"runtime.error.multitask.generic":
            @"多任务客人启动失败。下一步：重试一次，或先用单任务启动确认客人正常；仍失败时点「复制」把错误原文发给开发者排查。",
    };
    NSString *fallback = fallbacks[kind];
    NSString *localized = [NSBundle.mainBundle localizedStringForKey:kind
                                                                value:fallback
                                                                table:nil];
    return localized.length ? localized : fallback;
}

+ (NSArray<NSString*>*)lcUnorderedUrlSchemes {
    NSArray<NSString *> *defaultSchemes = @[@"livestore", @"livestore2", @"livestore3"];
    return defaultSchemes;
}

+ (NSArray<NSString*>*)lcUrlSchemes {
    NSArray<NSString *> *defaultSchemes = [self lcUnorderedUrlSchemes];
    NSSet<NSString *> *allowedSchemes = [NSSet setWithArray:defaultSchemes];
    NSMutableArray<NSString *> *result = [NSMutableArray array];

    id savedValue = [NSUserDefaults.lcSharedDefaults objectForKey:@"LCMultiLaunchPriority"];
    if([savedValue isKindOfClass:NSArray.class]) {
        for(id value in (NSArray *)savedValue) {
            if(![value isKindOfClass:NSString.class]) {
                continue;
            }

            NSString *scheme = [(NSString *)value lowercaseString];
            if(![allowedSchemes containsObject:scheme] || [result containsObject:scheme]) {
                continue;
            }

            [result addObject:scheme];
        }
    }

    for(NSString *scheme in defaultSchemes) {
        if(![result containsObject:scheme]) {
            [result addObject:scheme];
        }
    }

    return result;
}
@end
