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
/// - L2 disk cache under `Caches/AppArt/` storing verified image bytes + `.etag`
/// - Off-main `CGImageSourceCreateThumbnailAtIndex` downsampling (zero main-thread decode)
/// - In-flight fetch coalescing per `(pcId, appId, kind, etag, maxPixelSize)` key
/// - Compact JPEG thumbnail export helper for tvOS App Group Top Shelf (`group.com.tinkernorth.dish`)
package actor AppArtworkCache {
    package static let shared = AppArtworkCache()

    private static let maxDiskEntries = 320
    private static let memoryCountLimit = 180
    private static let memoryByteLimit = 48 * 1024 * 1024

    private let memory: NSCache<NSString, CGImage>
    private let diskDirectory: URL
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    package init(directory: URL? = nil) {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = Self.memoryCountLimit
        cache.totalCostLimit = Self.memoryByteLimit
        memory = cache
        if let directory {
            diskDirectory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            diskDirectory = base.appendingPathComponent("AppArt", isDirectory: true)
        }
    }

    /// Loads and downsamples artwork off-main, serving from L1 memory, L2 ETag
    /// disk cache, or authenticated LAN fetch (`If-None-Match` -> `304`).
    package func image(
        pcId: String,
        appId: String,
        kind: AppArtKind,
        etag: String?,
        maxPixelSize: Int,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtworkFetchResult
    ) async -> CGImage? {
        let clampedPx = max(64, min(maxPixelSize, 1920))
        let diskKey = Self.stableHashKey(pcId: pcId, appId: appId, kind: kind)
        let memKey = "\(diskKey):\(etag ?? ""):\(clampedPx)" as NSString

        if let cached = memory.object(forKey: memKey) {
            return cached
        }
        if let task = inFlight[memKey as String] {
            return await task.value
        }

        let task = Task<CGImage?, Never> {
            await self.resolveImage(
                diskKey: diskKey,
                memKey: memKey,
                expectedEtag: etag,
                maxPixelSize: clampedPx,
                fetch: fetch
            )
        }
        inFlight[memKey as String] = task
        let result = await task.value
        inFlight.removeValue(forKey: memKey as String)
        return result
    }

    /// Returns cached raw disk bytes for `(pcId, appId, kind)` if present on disk.
    package func cachedRawBytes(pcId: String, appId: String, kind: AppArtKind) -> Data? {
        let diskKey = Self.stableHashKey(pcId: pcId, appId: appId, kind: kind)
        let dataURL = diskDirectory.appendingPathComponent("\(diskKey).img")
        return try? Data(contentsOf: dataURL)
    }

    /// Evicts all in-memory and disk entries (useful for tests or memory pressure).
    package func clearAll() {
        memory.removeAllObjects()
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        try? FileManager.default.removeItem(at: diskDirectory)
    }

    /// Downsamples image bytes off-main via `CGImageSourceCreateThumbnailAtIndex`
    /// without decoding full-resolution uncompressed bitmaps onto the main thread.
    package nonisolated static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty else { return nil }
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
    /// for Apple TV App Group Top Shelf consumption (`D-104`).
    @discardableResult
    package nonisolated static func exportTopShelfThumbnail(
        from rawData: Data,
        to directory: URL,
        filename: String,
        maxPixelSize: Int = 640
    ) -> Bool {
        guard let cgImage = downsample(data: rawData, maxPixelSize: maxPixelSize),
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

    package nonisolated static func stableHashKey(pcId: String, appId: String, kind: AppArtKind) -> String {
        let input = "\(pcId)\u{1F}\(appId)\u{1F}\(kind.rawValue)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(16).map { String(format: "%02x", locale: ProtocolConstants.posixLocale, $0) }.joined()
    }

    // MARK: - Private Resolution

    private func resolveImage(
        diskKey: String,
        memKey: NSString,
        expectedEtag: String?,
        maxPixelSize: Int,
        fetch: @escaping @Sendable (_ ifNoneMatch: String?) async -> AppArtworkFetchResult
    ) async -> CGImage? {
        let dataURL = diskDirectory.appendingPathComponent("\(diskKey).img")
        let etagURL = diskDirectory.appendingPathComponent("\(diskKey).etag")
        let diskEtag = (try? String(contentsOf: etagURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let expectedEtag, !expectedEtag.isEmpty, diskEtag == expectedEtag,
           let diskData = try? Data(contentsOf: dataURL),
           let decoded = Self.downsample(data: diskData, maxPixelSize: maxPixelSize)
        {
            storeInMemory(decoded, forKey: memKey)
            return decoded
        }

        let reply = await fetch(diskEtag)
        if reply.notModified, let diskData = try? Data(contentsOf: dataURL),
           let decoded = Self.downsample(data: diskData, maxPixelSize: maxPixelSize)
        {
            storeInMemory(decoded, forKey: memKey)
            return decoded
        }
        if let rawData = reply.data, let decoded = Self.downsample(data: rawData, maxPixelSize: maxPixelSize) {
            writeToDisk(data: rawData, etag: reply.etag ?? expectedEtag, dataURL: dataURL, etagURL: etagURL)
            storeInMemory(decoded, forKey: memKey)
            return decoded
        }
        if let diskData = try? Data(contentsOf: dataURL),
           let decoded = Self.downsample(data: diskData, maxPixelSize: maxPixelSize)
        {
            storeInMemory(decoded, forKey: memKey)
            return decoded
        }
        return nil
    }

    private func storeInMemory(_ image: CGImage, forKey key: NSString) {
        let cost = image.bytesPerRow * image.height
        memory.setObject(image, forKey: key, cost: max(cost, 1))
    }

    private func writeToDisk(data: Data, etag: String?, dataURL: URL, etagURL: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        try? data.write(to: dataURL, options: .atomic)
        if let etag, !etag.isEmpty {
            try? Data(etag.utf8).write(to: etagURL, options: .atomic)
        }
        pruneDiskIfNeeded()
    }

    private func pruneDiskIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let images = urls.filter { $0.pathExtension == "img" }
        guard images.count > Self.maxDiskEntries else { return }
        let sorted = images.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        for victim in sorted.prefix(images.count - Self.maxDiskEntries) {
            try? fm.removeItem(at: victim)
            let sidecar = victim.deletingPathExtension().appendingPathExtension("etag")
            try? fm.removeItem(at: sidecar)
        }
    }
}
