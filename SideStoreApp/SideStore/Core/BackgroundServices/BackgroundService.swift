//
//  BackgroundService.swift
//  SideStore
//
//  Created by Magesh K on 15/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public protocol BackgroundService: Sendable {
    var isRunning: Bool { get }
    @discardableResult
    func start() -> Bool
    func stop()
    func prepare() async -> Bool
}

public extension BackgroundService {
    func prepare() async -> Bool { true }
}

public enum BackgroundServiceMode: String, CaseIterable, Sendable {
    case audio
    case location

    public var displayName: String {
        switch self {
        case .audio:
            return "Audio"
        case .location:
            return "Location"
        }
    }

    public var subtitle: String {
        switch self {
        case .audio:
            return "Silent keepalive background audio loop"
        case .location:
            return "Low-power keepalive background location"
        }
    }
}

public final class BackgroundServiceManager: @unchecked Sendable {
    public static var shared: any BackgroundService {
        service(for: UserDefaults.standard.backgroundServiceMode)
    }

    public static func service(for mode: BackgroundServiceMode) -> any BackgroundService {
        switch mode {
        case .audio:
            return BackgroundAudioService.shared
        case .location:
            return BackgroundLocationService.shared
        }
    }

    // Number of live BackgroundActivity tokens. Only mutated on the main actor.
    nonisolated(unsafe) private static var activityCount = 0

    @MainActor
    fileprivate static func beginActivity() {
        activityCount += 1
        ensureBackgroundServicesStarted()
    }

    @MainActor
    fileprivate static func endActivity() {
        activityCount = max(0, activityCount - 1)
        ensureBackgroundServicesStarted()
    }

    public static func stop() {
        shared.stop()
    }

    public static func switchTo(mode: BackgroundServiceMode) {
        shared.stop()
        UserDefaults.standard.backgroundServiceMode = mode
        if UserDefaults.standard.isBackgroundServiceEnabled {
            // Ask for location permission now rather than in the middle of an operation
            if mode == .location {
                Task { @MainActor in _ = await BackgroundLocationService.shared.prepare() }
            }
            ensureBackgroundServicesStarted()
        }
    }

    public static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.isBackgroundServiceEnabled = enabled
        if enabled {
            ensureBackgroundServicesStarted()
        } else {
            stop()
        }
    }

    public static func setKeepsAliveWhileIdle(_ keepsAlive: Bool) {
        UserDefaults.standard.isIdleBackgroundKeepaliveEnabled = keepsAlive
        ensureBackgroundServicesStarted()
    }

    /// Starts the keepalive only if it is currently needed, and stops it otherwise.
    @discardableResult
    public static func ensureBackgroundServicesStarted() -> Bool {
        guard UserDefaults.standard.isBackgroundServiceEnabled,
              UserDefaults.standard.isIdleBackgroundKeepaliveEnabled || activityCount > 0 else {
            stop()
            return false
        }
        if !shared.isRunning {
            return shared.start()
        }
        return true
    }

    private init() {}
}

/// Keeps the app alive in the background for as long as this object is retained.
public final class BackgroundActivity: Sendable {
    @MainActor
    public init() {
        BackgroundServiceManager.beginActivity()
    }

    deinit {
        Task { @MainActor in BackgroundServiceManager.endActivity() }
    }
}
