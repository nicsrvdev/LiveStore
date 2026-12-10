//  LCSharedUtils.h — include guard: both bridging headers
//  (LiveContainerSwiftUI and SideStoreSupport) #include this file,
//  and importing the SideStoreSupport module from Swift pulls its
//  bridging header in a second time in the same compilation, so
//  without a guard the @interface is defined twice and the build
//  fails with "duplicate interface definition for class
//  'LCSharedUtils'".
#ifndef LCSharedUtils_h
#define LCSharedUtils_h

@import Foundation;

@interface LCSharedUtils : NSObject
+ (NSString*) teamIdentifier;
+ (NSString *)appGroupID;
// Pure app-group selection (unit-tested): entitled identifiers
// from the running process's own entitlements, candidate
// container paths by group id, and the group ids whose
// container actually holds the LiveStore guest root
// (LiveStore/Applications). A group whose container holds the
// guest root wins over a merely-entitled empty container:
// after a sideload resign the host and the LiveProcess appex
// can be entitled to different forms of the group (bare vs
// team-suffixed), and containerURLForSecurityApplicationGroup
// Identifier returns a non-nil path even for a group this
// process cannot really use, so "first non-nil container"
// picks an empty container in the appex and the shared guest
// bundle then reads as missing (multitask launch only;
// classic launch in the host process resolved correctly).
+ (NSString *)selectAppGroupIDWithBase:(NSString *)base
                              entitled:(NSArray<NSString *> *)entitled
                        candidatePaths:(NSDictionary<NSString *, NSString *> *)candidatePaths
                        markerGroupIDs:(NSSet<NSString *> *)markerGroupIDs;
+ (NSURL*) appGroupPath;
+ (NSString *)certificatePassword;
// P8-021: JITLess diagnose backend state (readability only, no values).
+ (BOOL)certificatePasswordItemReadable;
+ (NSDictionary *)certificateKeychainDiagnostics;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
+ (BOOL)launchToGuestAppWithURL:(NSURL *)url;
+ (void)setWebPageUrlForNextLaunch:(NSString*)urlString;
+ (BOOL)isLCSchemeInUse:(NSString*)lc;
+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName;
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57;
+ (void)moveSharedAppFolderBack;
+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut;
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID;
+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId;
// Multitask dlopen sandbox fallback decision (pure, unit-tested).
// The dyld mmap hook only acts when an executable mmap already
// failed, so enabling it for shared (app-group) guests too is a
// no-op when the appex really is entitled to the group holding
// the guest, and the only recovery when it is not (bare vs
// team-suffixed group after a resign: the security-scoped
// bookmark then grants file read/write but not executable
// mmap, and dlopen dies with "file system sandbox blocked
// mmap()"). Shared-ness is therefore deliberately not an input.
+ (BOOL)multitaskDlopenHookEnabledWithCertificate:(BOOL)hasCertificate
                                    isLiveProcess:(BOOL)isLiveProcess
                                      isSideStore:(BOOL)isSideStore;
// Application-groups from this process's actual signed
// entitlements (empty when unreadable); diagnostic use only.
+ (NSArray<NSString *> *)entitledAppGroupIdentifiers;
// Guest launch error presentation (pure classification,
// unit-tested): kind is a Localizable key; the readable
// message is a short explanation plus next step, while the
// raw error stays untouched for the copy button / logs.
+ (NSString *)guestLaunchErrorKindForRawMessage:(NSString *)rawMessage;
+ (NSString *)readableGuestLaunchErrorMessage:(NSString *)rawMessage;
+ (NSArray<NSString*>*)lcUnorderedUrlSchemes;
+ (NSArray<NSString*>*)lcUrlSchemes;
@end

#endif /* LCSharedUtils_h */
