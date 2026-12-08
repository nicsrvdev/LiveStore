// main.swift — LiveStore Phase 3 Wave L (L1)
//
// The app entry point. Before SwiftUI starts, the vendored launch core
// checks the `selected` handoff: if a guest was selected (classic
// relaunch path), this jumps to the guest's main and never returns.
// Otherwise the normal SwiftUI UI starts.
//
// Note: this file is the entry point (top-level code), so `LiveStoreApp`
// must NOT carry `@main` — the two entry points would conflict.

import Foundation

LiveStoreRunGuestIfSelected(CommandLine.argc, CommandLine.unsafeArgv)
LiveStoreApp.main()
