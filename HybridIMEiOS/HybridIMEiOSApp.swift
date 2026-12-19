//
//  HybridIMEiOSApp.swift
//  HybridIMEiOS
//
//  Created by Sunny Yu on 21/8/2026.
//

import SwiftUI

@main
struct HybridIMEiOSApp: App {
    @State private var clipboardSync = ClipboardCloudSync()

    var body: some Scene {
        WindowGroup {
            ContentView(clipboardSync: clipboardSync)
        }
        .backgroundTask(.appRefresh(ClipboardCloudSync.backgroundTaskID)) {
            await clipboardSync.synchronize()
        }
    }
}
