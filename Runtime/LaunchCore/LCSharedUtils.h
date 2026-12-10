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
+ (NSArray<NSString*>*)lcUnorderedUrlSchemes;
+ (NSArray<NSString*>*)lcUrlSchemes;
@end

#endif /* LCSharedUtils_h */
