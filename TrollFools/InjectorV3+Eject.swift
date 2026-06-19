//
//  InjectorV3+Eject.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import CocoaLumberjackSwift
import Foundation

extension InjectorV3 {
    // MARK: - Instance Methods

    func ejectAll(shouldDesist: Bool) throws {
        var assetURLs: [URL]

        assetURLs = injectedAssetURLsInBundle(bundleURL)
        if !assetURLs.isEmpty {
            try eject(assetURLs, shouldDesist: shouldDesist)
        } else {
            // Even if no injected assets are detected in the list, there may be
            // residual CydiaSubstrate.framework and backup files left behind.
            // This handles the edge case where the plugin dylib was removed but
            // CydiaSubstrate.framework and .troll-fools.bak backups remain,
            // causing the app to still appear as "injected" and substrate to load.
            try cleanupResidualInjectionArtifacts()
        }

        if shouldDesist {
            assetURLs = persistedAssetURLs(bid: appID)
            if !assetURLs.isEmpty {
                desist(assetURLs)
            }
        }
    }

    func eject(_ assetURLs: [URL], shouldDesist: Bool) throws {
        precondition(!assetURLs.isEmpty, "No asset to eject.")
        terminateApp()

        if shouldDesist {
            desist(assetURLs)
        } else {
            persistIfNecessary(assetURLs)
        }

        try ejectBundles(assetURLs
            .filter { $0.pathExtension.lowercased() == "bundle" })

        try ejectDylibsAndFrameworks(assetURLs
            .filter { $0.pathExtension.lowercased() == "dylib" || $0.pathExtension.lowercased() == "framework" })
    }

    // MARK: - Private Methods

    fileprivate func ejectBundles(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        for assetURL in assetURLs {
            guard checkIsInjectedBundle(assetURL) else {
                continue
            }

            try? cmdRemove(assetURL, recursively: true)
        }
    }

    fileprivate func ejectDylibsAndFrameworks(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        let targetURLs = try collectModifiedMachOs()
        if targetURLs.isEmpty {
            // No modified Mach-Os found (backup files missing).
            // Still attempt to remove the asset files and clean up substrate.
            DDLogWarn("No modified Mach-Os found (no backups), performing best-effort cleanup", ddlog: logger)

            for assetURL in assetURLs {
                try? cmdRemove(assetURL, recursively: checkIsDirectory(assetURL))
            }

            // If no more injected assets remain, remove CydiaSubstrate.framework
            if !hasInjectedAssetByTrollFools {
                let substrateFwkURL = bundleURL.appendingPathComponent("Frameworks/\(Self.substrateFwkName)", isDirectory: true)
                try? cmdRemove(substrateFwkURL, recursively: true)
            }
            return
        }

        DDLogInfo("Modified Mach-Os \(targetURLs.map { $0.path })", ddlog: logger)

        for assetURL in assetURLs {
            try targetURLs.forEach {
                try removeLoadCommandOfAsset(assetURL, from: $0)
            }
            try? cmdRemove(assetURL, recursively: checkIsDirectory(assetURL))
        }

        // Check if there are still TrollFools-injected assets remaining.
        // Use hasInjectedAssetByTrollFools which only counts assets we actually injected,
        // not third-party dylibs that the app ships with.
        if !hasInjectedAssetByTrollFools {
            // No more injected assets — restore original Mach-Os from backup.
            DDLogInfo("No TrollFools-injected assets remaining, restoring backups", ddlog: logger)
            try targetURLs.forEach { try restoreAlternate($0) }

            let substrateFwkURL = bundleURL.appendingPathComponent("Frameworks/\(Self.substrateFwkName)", isDirectory: true)
            try? cmdRemove(substrateFwkURL, recursively: true)
        } else {
            // Still has other injected assets — re-sign with force to ensure consistency.
            DDLogInfo("Other injected assets still present, force re-signing modified Mach-Os", ddlog: logger)
            try targetURLs.forEach {
                try cmdCoreTrustBypassForced($0, teamID: teamID)
                try cmdChangeOwnerToInstalld($0)
            }
        }
    }

    fileprivate func collectModifiedMachOs() throws -> [URL] {
        try frameworkMachOsInBundle(bundleURL)
            .filter { hasAlternate($0) }.elements
    }

    // MARK: - Residual Cleanup

    /// Cleans up residual injection artifacts when no injected assets are detected
    /// but CydiaSubstrate.framework or backup files still exist.
    ///
    /// This handles the scenario where:
    /// - The plugin dylib was manually deleted or lost
    /// - A previous eject partially failed
    /// - The plugin list shows empty but the app still appears "injected"
    fileprivate func cleanupResidualInjectionArtifacts() throws {
        let substrateFwkURL = bundleURL.appendingPathComponent("Frameworks/\(Self.substrateFwkName)", isDirectory: true)
        let substrateExists = FileManager.default.fileExists(atPath: substrateFwkURL.path)

        // Find any Mach-Os that still have backup files
        let backedUpMachOs: [URL] = (try? frameworkMachOsInBundle(bundleURL)
            .filter { hasAlternate($0) }.elements) ?? []

        guard substrateExists || !backedUpMachOs.isEmpty else {
            return // Nothing to clean up
        }

        DDLogInfo("Cleaning up residual injection artifacts: substrate=\(substrateExists), backups=\(backedUpMachOs.count)", ddlog: logger)

        terminateApp()

        // Restore all backed-up Mach-Os to their original state
        for machO in backedUpMachOs {
            do {
                try restoreAlternate(machO)
                DDLogInfo("Restored backup for \(machO.lastPathComponent)", ddlog: logger)
            } catch {
                DDLogError("Failed to restore backup for \(machO.lastPathComponent): \(error)", ddlog: logger)
            }
        }

        // Remove CydiaSubstrate.framework
        if substrateExists {
            try? cmdRemove(substrateFwkURL, recursively: true)
            DDLogInfo("Removed residual CydiaSubstrate.framework", ddlog: logger)
        }
    }

    // MARK: - Load Commands

    fileprivate func removeLoadCommandOfAsset(_ assetURL: URL, from target: URL) throws {
        let name = try loadCommandNameOfAsset(assetURL)
        try cmdRemoveLoadCommandDylib(target, name: name)
    }
}
