// LCBootstrap.h — LiveStore Phase 3 Wave L (L1)
//
// Entry points into the vendored launch core (LCBootstrap.m). The new
// app is the UI itself: there is no LiveContainerSwiftUI framework to
// dlopen, so the C entry only decides "run the selected guest, or start
// the SwiftUI UI".

#import <Foundation/Foundation.h>

/// Run the guest selected in the `selected` UserDefaults handoff, if
/// any. On success this never returns (it jumps to the guest's main).
/// It returns only when there is no guest to run, or when the guest
/// launch failed (the failure is recorded in the `error` UserDefaults
/// key for the UI to surface); the caller then starts the normal UI.
/// The LiveProcess appex (L2) calls this too: there, a return means
/// "no guest to run" and the caller exits instead of starting UI.
void LiveStoreRunGuestIfSelected(int argc, char **argv);

/// Run a guest extension from a LiveProcess request dictionary (used by
/// the LivePlugIn server path, L2). Returns nil on success, or an error
/// string. Like the classic path, a successful call never returns (it
/// jumps to the guest extension's main).
NSString *LCRunGuestExtension(NSDictionary *request, int argc, char *argv[], char *envp[], char *apple[]);
