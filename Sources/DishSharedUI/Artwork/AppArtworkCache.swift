// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreGraphics
import CryptoKit
import DishCore
import DishEngine
import Foundation
import ImageIO
import UIKit

/// Actor-isolated authenticated offline game artwork cache (`D-104`):
/// - L1 in-memory `NSCache<NSString, CGImage>` bounded by item count and cost
/// - L2 disk cache under `Caches/AppArt/` storing validated (`<= 4 MiB`,
///   PNG/JPEG/WebP magic-byte checked) image bytes + `.etag` (or 24 h TTL for
///   nil-ETag entries like Moonlight `/appasset`)
/// - Off-main `CGImageSourceCreateThumbnailAtIndex` downsampling (zero main-thread decode)
/// - In-flight fetch coalescing per source `(pcId, appId, kind)` key so multi-size
///   views share ONE download and never race writing `.img`/`.etag`
/// - Periodic O(N) disk pruning enforcing both entry count (`320`) and total
///   byte budget (`64 MiB`)
/// - Compact JPEG thumbnail export & orphan pruning for Apple TV App Group Top Shelf
package actor AppArtworkCache {
    package static let shared = AppArtworkCache()

    private static let maxDiskEntries = 320
    private static let maxDiskBytes = 64 * 1024 * 1024
    private static let pruneWriteInterval = 16
    private static let memoryCountLimit = 180
    private static let memoryByteLimit = 48 * 1024 * 1024
    package static let defaultNilEtagTtlSeconds: TimeInterval = 24 * 60 * 60

    private let memory: NSCache<NSString, CGImage>
    private let diskDirectory: URL
    private let nilEtagTtlSeconds: TimeInterval
    private let maxDiskEntryCount: Int
    private let maxDiskByteBudget: Int
    private var inFlightFetches: [String: Task<Data?, Never>] = [:]
    private var writesSinceLastPrune = 0
    private var estimatedDiskBytes = 0

    package init(
        directory: URL? = nil,
        nilEtagTtlSeconds: TimeInterval = AppArtworkCache.defaultNilEtagTtlSeconds,
        maxDiskEntries: Int = AppArtworkCache.maxDiskEntries,
        maxDiskBytes: Int = AppArtworkCache.maxDiskBytes
    ) {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = Self.memoryCountLimit
        cache.totalCostLimit = Self.memoryByteLimit
        memory = cache
        self.nilEtagTtlSeconds = nilEtagTtlSeconds
        maxDiskEntryCount = max(1, maxDiskEntries)
        maxDiskByteBudget = max(1024, maxDiskBytes)
        if let directory {
            diskDirectory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            diskDirectory = base.appendingPathComponent("AppArt", isDirectory: true)
        }
    }

    /// Loads and downsamples artwork off-main, serving from L1 memory, L2 ETag
    /// (or 24 h nil-ETag TTL) disk cache, or coalesced authenticated LAN fetch.
    package func image(
        pcId: String,
        appId: String,
        kind: AppArtKind,
        etag: String?,
        maxPixelSize: Int,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtworkFetchResult
    ) async -> CGImage? {
        let clampedPx = max(64, min(maxPixelSize, 1920))
        let diskKey = Self.diskFileKey(pcId: pcId, appId: appId, kind: kind)
        let memKey = "\(diskKey):\(etag ?? ""):\(clampedPx)" as NSString

        if let cached = memory.object(forKey: memKey) {
            return cached
        }
        if let diskData = freshDiskBytes(diskKey: diskKey, expectedEtag: etag),
           let decoded = Self.downsample(data: diskData, maxPixelSize: clampedPx)
        {
            storeInMemory(decoded, forKey: memKey)
            return decoded
        }

        let rawData: Data?
        if let existingTask = inFlightFetches[diskKey] {
            rawData = await existingTask.value
        } else {
            let task = Task<Data?, Never> {
                await self.fetchAndPersistRawBytes(
                    diskKey: diskKey,
                    expectedEtag: etag,
                    fetch: fetch
                )
            }
            inFlightFetches[diskKey] = task
            rawData = await task.value
            inFlightFetches.removeValue(forKey: diskKey)
        }
        guard let rawData, let decoded = Self.downsample(data: rawData, maxPixelSize: clampedPx) else {
            return nil
        }
        storeInMemory(decoded, forKey: memKey)
        return decoded
    }

    /// Returns validated cached raw disk bytes for `(pcId, appId, kind)` if present on disk.
    package func cachedRawBytes(pcId: String, appId: String, kind: AppArtKind) -> Data? {
        let diskKey = Self.diskFileKey(pcId: pcId, appId: appId, kind: kind)
        return readValidatedDiskBytes(diskKey: diskKey)
    }

    /// Evicts all cached disk and memory artwork belonging to `pcId` (called on `forget(pcId)`).
    package func evictHost(pcId: String) {
        let prefix = Self.hostHashPrefix(pcId: pcId)
        memory.removeAllObjects()
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: nil, options: []) else {
            return
        }
        for url in urls where url.lastPathComponent.hasPrefix(prefix) {
            try? fm.removeItem(at: url)
        }
    }

    /// Evicts all in-memory and disk entries (useful for tests or memory pressure).
    package func clearAll() {
        memory.removeAllObjects()
        inFlightFetches.values.forEach { $0.cancel() }
        inFlightFetches.removeAll()
        writesSinceLastPrune = 0
        estimatedDiskBytes = 0
        try? FileManager.default.removeItem(at: diskDirectory)
    }

    /// Downsamples validated PNG/JPEG/WebP bytes (`<= 4 MiB`) off-main via
    /// `CGImageSourceCreateThumbnailAtIndex` without decoding full bitmaps on main.
    package nonisolated static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        guard AppArtworkValidation.isValidImagePayload(data) else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    /// Writes a compact JPEG thumbnail (`<= maxPixelSize`) into `directory/filename`
    /// for Apple TV App Group Top Shelf consumption (`D-104`). Strictly enforces
    /// `^[0-9a-fA-F]{16,64}\.jpg$` and `<= 4 MiB` PNG/JPEG/WebP input validation.
    @discardableResult
    package nonisolated static func exportTopShelfThumbnail(
        from rawData: Data,
        to directory: URL,
        filename: String,
        maxPixelSize: Int = 640
    ) -> Bool {
        guard AppArtworkValidation.isValidTopShelfFilename(filename),
              let cgImage = downsample(data: rawData, maxPixelSize: maxPixelSize),
              let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.82) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(filename)
        do {
            try jpeg.write(to: target, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes orphaned files from the App Group `TopShelfArt/` directory that
    /// are no longer referenced by the current Top Shelf snapshot.
    package nonisolated static func pruneTopShelfDirectory(_ directory: URL, keeping validFilenames: Set<String>) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: []) else {
            return
        }
        for url in urls where !validFilenames.contains(url.lastPathComponent) {
            try? fm.removeItem(at: url)
        }
    }

    package nonisolated static func hostHashPrefix(pcId: String) -> String {
        let digest = SHA256.hash(data: Data(pcId.utf8))
        let hex = digest.prefix(4).map { String(format: "%02x", locale: ProtocolConstants.posixLocale, $0) }.joined()
        return "\(hex)_"
    }

    package nonisolated static func diskFileKey(pcId: String, appId: String, kind: AppArtKind) -> String {
        hostHashPrefix(pcId: pcId) + stableHashKey(pcId: pcId, appId: appId, kind: kind)
    }

    package nonisolated static func stableHashKey(pcId: String, appId: String, kind: AppArtKind) -> String {
        let input = "\(pcId)\u{1F}\(appId)\u{1F}\(kind.rawValue)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(16).map { String(format: "%02x", locale: ProtocolConstants.posixLocale, $0) }.joined()
    }

    // MARK: - Private Resolution

    private func freshDiskBytes(diskKey: String, expectedEtag: String?) -> Data? {
        let dataURL = diskDirectory.appendingPathComponent("\(diskKey).img")
        let etagURL = diskDirectory.appendingPathComponent("\(diskKey).etag")
        let diskEtag = readDiskEtag(from: etagURL)
        if let expectedEtag, !expectedEtag.isEmpty {
            guard diskEtag == expectedEtag else { return nil }
            return readValidatedDiskBytes(diskKey: diskKey)
        }
        guard diskEtag == nil,
              let mtime = (try? dataURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
              Date().timeIntervalSince(mtime) < nilEtagTtlSeconds else
        {
            return nil
        }
        return readValidatedDiskBytes(diskKey: diskKey)
    }

    private func fetchAndPersistRawBytes(
        diskKey: String,
        expectedEtag: String?,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtworkFetchResult
    ) async -> Data? {
        let dataURL = diskDirectory.appendingPathComponent("\(diskKey).img")
        let etagURL = diskDirectory.appendingPathComponent("\(diskKey).etag")
        let diskEtag = readDiskEtag(from: etagURL)

        let reply = await fetch(diskEtag)
        if reply.notModified, let diskData = readValidatedDiskBytes(diskKey: diskKey) {
            return diskData
        }
        if let rawData = reply.data, AppArtworkValidation.isValidImagePayload(rawData) {
            writeToDisk(data: rawData, etag: reply.etag ?? expectedEtag, dataURL: dataURL, etagURL: etagURL)
            return rawData
        }
        return readValidatedDiskBytes(diskKey: diskKey)
    }

    private func readDiskEtag(from etagURL: URL) -> String? {
        guard let raw = try? String(contentsOf: etagURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func readValidatedDiskBytes(diskKey: String) -> Data? {
        let dataURL = diskDirectory.appendingPathComponent("\(diskKey).img")
        guard let diskData = try? Data(contentsOf: dataURL) else { return nil }
        guard AppArtworkValidation.isValidImagePayload(diskData) else {
            let etagURL = diskDirectory.appendingPathComponent("\(diskKey).etag")
            try? FileManager.default.removeItem(at: dataURL)
            try? FileManager.default.removeItem(at: etagURL)
            return nil
        }
        return diskData
    }

    private func storeInMemory(_ image: CGImage, forKey key: NSString) {
        let cost = image.bytesPerRow * image.height
        memory.setObject(image, forKey: key, cost: max(cost, 1))
    }

    private func writeToDisk(data: Data, etag: String?, dataURL: URL, etagURL: URL) {
        guard AppArtworkValidation.isValidImagePayload(data) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        try? data.write(to: dataURL, options: .atomic)
        if let etag, !etag.isEmpty {
            try? Data(etag.utf8).write(to: etagURL, options: .atomic)
        } else {
            try? fm.removeItem(at: etagURL)
        }
        writesSinceLastPrune += 1
        estimatedDiskBytes += data.count
        if writesSinceLastPrune >= Self.pruneWriteInterval || estimatedDiskBytes > maxDiskByteBudget {
            pruneDiskIfNeeded()
        }
    }

    private struct DiskEntry {
        let url: URL
        let modified: Date
        let bytes: Int
    }

    private func pruneDiskIfNeeded() {
        writesSinceLastPrune = 0
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries: [DiskEntry] = []
        var totalBytes = 0
        for url in urls where url.pathExtension == "img" {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = vals?.fileSize ?? 0
            entries.append(DiskEntry(
                url: url,
                modified: vals?.contentModificationDate ?? .distantPast,
                bytes: size
            ))
            totalBytes += size
        }
        estimatedDiskBytes = totalBytes
        guard entries.count > maxDiskEntryCount || totalBytes > maxDiskByteBudget else { return }
        entries.sort { $0.modified < $1.modified }
        var remainingCount = entries.count
        for victim in entries {
            guard remainingCount > maxDiskEntryCount || totalBytes > maxDiskByteBudget else { break }
            try? fm.removeItem(at: victim.url)
            let sidecar = victim.url.deletingPathExtension().appendingPathExtension("etag")
            try? fm.removeItem(at: sidecar)
            remainingCount -= 1
            totalBytes = max(0, totalBytes - victim.bytes)
        }
        estimatedDiskBytes = totalBytes
    }
}
