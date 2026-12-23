import AppKit
import Foundation
import Observation
import SwiftUI

/// Keeps SwiftUI and AppKit appearance locked in sync with macOS System Settings.
/// Fixes the macOS SwiftUI quirk where `.preferredColorScheme(nil)` fails to reset
/// a prior `.dark`/`.light` override or misses live Dark↔Light transitions.
@MainActor
@Observable
final class AppearanceController {
    static let shared = AppearanceController()

    private(set) var systemColorScheme: ColorScheme = AppearanceController.detectSystemColorScheme()
    private var currentMode: AppearanceMode = .system

    private var themeObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var windowKeyObserver: NSObjectProtocol?
    private var appearanceObservation: NSKeyValueObservation?

    private init() {
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSystemScheme()
            }
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncWindowAppearances()
                self?.refreshSystemScheme()
            }
        }

        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncWindowAppearances()
            }
        }

        installAppearanceObservationIfNeeded()
    }

    func resolvedColorScheme(for mode: AppearanceMode) -> ColorScheme {
        mode.colorScheme ?? systemColorScheme
    }

    func apply(mode: AppearanceMode) {
        currentMode = mode
        syncWindowAppearances()
        if mode == .system {
            refreshSystemScheme()
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.refreshSystemScheme()
            }
        }
    }

    private func installAppearanceObservationIfNeeded() {
        guard appearanceObservation == nil, let app = NSApp else { return }
        appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentMode == .system else { return }
                self.refreshSystemScheme()
            }
        }
    }

    private func syncWindowAppearances() {
        guard let app = NSApp else { return }
        installAppearanceObservationIfNeeded()
        let target: NSAppearance?
        switch currentMode {
        case .system:
            target = nil
        case .dark:
            target = NSAppearance(named: .darkAqua)
        case .light:
            target = NSAppearance(named: .aqua)
        }
        if app.appearance?.name != target?.name {
            app.appearance = target
        }
        for window in app.windows {
            if window.appearance?.name != target?.name {
                window.appearance = target
            }
        }
    }

    private func refreshSystemScheme() {
        let detected = Self.detectSystemColorScheme()
        if detected != systemColorScheme {
            systemColorScheme = detected
        }
    }

    static func detectSystemColorScheme() -> ColorScheme {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let style = CFPreferencesCopyAppValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication
        ) as? String, style.caseInsensitiveCompare("Dark") == .orderedSame {
            return .dark
        }
        if let app = NSApp,
           app.appearance == nil,
           let match = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]),
           match == .darkAqua {
            return .dark
        }
        return .light
    }
}
