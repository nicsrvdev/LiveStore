@import Foundation;
@import MachO;

typedef void (^LCParseMachOCallback)(const char *path, struct mach_header_64 *header, int fd, void* filePtr);

#define PATCH_EXEC_RESULT_NO_SPACE_FOR_TWEAKLOADER 1
#define PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH 2
#define PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL 4

void LCPatchAppBundleFixupARM64eSlice(NSURL *bundleURL);
NSString *LCParseMachO(const char *path, bool readOnly, NS_NOESCAPE LCParseMachOCallback callback);
void LCPatchAddRPath(const char *path, struct mach_header_64 *header);
int LCPatchExecSlice(const char *path, struct mach_header_64 *header, bool doInject);
void LCChangeMachOUUID(struct mach_header_64 *header);
const uint8_t* LCGetMachOUUID(struct mach_header_64 *header);
bool LCIsMachOEncrypted(struct mach_header_64 *header);
uint64_t LCFindSymbolOffset(const char *basePath, const char *symbol);
struct mach_header_64 *LCGetLoadedImageHeader(int i0, const char* name);
NSString* getEntitlementXML(struct mach_header_64* header, void** entitlementXMLPtrOut);
NSString* getExecutableEntitlementXML(NSString* path);
bool checkCodeSignature(const char* path);
// Detailed variant (P8-022): returns nil when valid, otherwise a
// human-readable failure reason (stage + errno / F_CHECK_LV message)
// so callers can surface the real cause instead of a bare key.
NSString* checkCodeSignatureDetailed(const char* path, bool* validOut);

// Private dyld SPI: the SDK version a Mach-O image was built against.
// Base declared it in `LCUtils.h:14`, which is NOT vendored (D-10);
// the public `<mach-o/dyld.h>` does not declare it.
uint32_t dyld_get_sdk_version(const struct mach_header* mh);
