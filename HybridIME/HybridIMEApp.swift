//
//  HybridIMEApp.swift
//  HybridIME
//
//  Created by Sunny Yu on 12/6/2026.
//

import AppKit
import Carbon
import InputMethodKit
import OSLog

@MainActor
final class InputResources {
    static let shared = InputResources()

    private(set) var cangjieDecoder: CangjieDecoder?
    private(set) var bilingualDictionary: BilingualDictionary?
    private(set) var associationDictionary: AssociationDictionary?
    private var isLoading = false

    private init() {}

    func preload() {
        guard !isLoading, cangjieDecoder == nil else { return }
        isLoading = true

        let lexicon = StaticLexicon()
        bilingualDictionary = BilingualDictionary(lexicon: lexicon)
        associationDictionary = AssociationDictionary(lexicon: lexicon)
        cangjieDecoder = CangjieDecoder(lexicon: lexicon)
        isLoading = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let inputSourceLogger = Logger(
        subsystem: "com.sunny.inputmethod.hybridime",
        category: "InputSourceDiagnostic"
    )
    private var inputMethodServer: IMKServer?
    private var applicationDeactivationObserver: NSObjectProtocol?
    private var inputSourceObserver: NSObjectProtocol?
    private var lastInputSourceID: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard
            let connectionName = Bundle.main.object(
                forInfoDictionaryKey: "InputMethodConnectionName"
            ) as? String,
            let bundleIdentifier = Bundle.main.bundleIdentifier
        else {
            assertionFailure("Missing input method bundle configuration")
            return
        }

        inputMethodServer = IMKServer(
            name: connectionName,
            bundleIdentifier: bundleIdentifier
        )
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordInputSource()
            }
        }
        recordInputSource()
        applicationDeactivationObserver = NSWorkspace.shared
            .notificationCenter
            .addObserver(
                forName: NSWorkspace.didDeactivateApplicationNotification,
                object: nil,
                queue: .main
            ) { notification in
                MainActor.assumeIsolated {
                    CandidateWindowController.shared.hide()
                    if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        MacClipboardWindowController.shared.applicationDidDeactivate(pid: app.processIdentifier)
                    }
                }
            }
        MacClipboardWindowController.shared.start()
        InputResources.shared.preload()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
        }
        if let applicationDeactivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(
                applicationDeactivationObserver
            )
        }
    }

    private func recordInputSource() {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else { return }
        let currentID = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
        guard currentID != lastInputSourceID else { return }
        let appID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        let previousID = lastInputSourceID ?? "unknown"
        lastInputSourceID = currentID
        Self.inputSourceLogger.notice(
            "source previous=\(previousID, privacy: .public) current=\(currentID, privacy: .public) app=\(appID, privacy: .public)"
        )
    }
}

@main
enum HybridIMEApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let appDelegate = AppDelegate()
        application.delegate = appDelegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}
