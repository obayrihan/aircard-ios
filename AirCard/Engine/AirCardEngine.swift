import UIKit
import Darwin
import ImageIO

enum AirCardError: LocalizedError {
    case accessDenied(String)
    case io(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied(let message): return message
        case .io(let message): return message
        case .invalidInput(let message): return message
        }
    }
}

struct WalletCard: Identifiable, Hashable {
    let hash: String
    let directory: String
    let name: String
    let detail: String

    var id: String { hash }
    var shortHash: String { String(hash.prefix(12)) }
}

struct AccessStatus {
    let directAccess: Bool
    let worseQueryAvailable: Bool
    let worseQuerySupportedOS: Bool
    let appGroup: String?
    let hotdogCarrierState: Int
    let hotdogStatus: String
    let route: Int

    var isReady: Bool {
        directAccess || worseQueryAvailable || hotdogCarrierState == 2
    }

    var carrierDescription: String {
        if directAccess { return "Not needed (direct access)" }
        switch hotdogCarrierState {
        case 2: return "Ready"
        case 1: return "Unchecked"
        default: return "Needs relay folder"
        }
    }

    var routeDescription: String {
        switch route {
        case 1: return "Prefer hotd0g"
        case 2: return "worse_query only"
        default: return "Automatic"
        }
    }

    var summary: String {
        if directAccess { return "Direct access (no sandbox)" }
        if worseQueryAvailable { return "worse_query available" }
        if hotdogCarrierState == 2 { return "hotd0g ready" }
        return "Access not ready"
    }
}

struct RestoreResult {
    let restoredFiles: [String]
    let removedFiles: [String]
    let clearedCaches: Int
}

struct BackupSummary {
    let unitCount: Int
    let fileCount: Int
    let pathDescription: String
}

private struct CardStateManifest: Codable {
    let hash: String
    let createdAt: String
    let originalExisted: [String: Bool]
}

private struct BackupFile {
    let unit: String
    let url: URL
    let timestamp: Date?
}

private struct CardBackupInfo {
    var assetBackups: [String: [BackupFile]] = [:]
    var timestamps: [Date] = []

    var hasAny: Bool {
        !assetBackups.isEmpty || !timestamps.isEmpty
    }

    var earliest: Date? {
        timestamps.min()
    }
}

final class AirCardEngine {
    static let shared = AirCardEngine()

    static let cardsRoot = "/private/var/mobile/Library/Passes/Cards"
    static let cardAssetNames = [
        "cardBackgroundCombined@3x.png",
        "cardBackgroundCombined@2x.png",
        "cardBackgroundCombined.pdf",
    ]
    static let cardCacheFiles = ["FrontFace", "PlaceHolder", "Preview"]

    private let artworkCache = NSCache<NSString, UIImage>()
    private let thumbnailCache = NSCache<NSString, UIImage>()

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter
    }()

    private static let shortStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private init() {
        artworkCache.countLimit = 16
        thumbnailCache.countLimit = 64
    }

    // MARK: - Local storage paths

    private var backupRootURL: URL {
        URL(fileURLWithPath: wq_backup_root(), isDirectory: true)
    }

    private var manifestDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("AirCardState", isDirectory: true)
    }

    private func manifestURL(for hash: String) -> URL {
        manifestDirectoryURL.appendingPathComponent("\(hash).json")
    }

    // MARK: - Access status

    private func hasDirectNoSandboxAccess() -> Bool {
        typealias SandboxCheckFn = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else {
            return false
        }
        let sandboxCheck = unsafeBitCast(sym, to: SandboxCheckFn.self)
        return sandboxCheck(getpid(), nil, 0) == 0
    }

    func accessStatus() -> AccessStatus {
        let route = wq_access_route()
        let direct = hasDirectNoSandboxAccess()
        return AccessStatus(
            directAccess: direct,
            worseQueryAvailable: wq_worse_query_available(),
            worseQuerySupportedOS: wq_worse_query_supported_os(),
            appGroup: wq_app_group(),
            hotdogCarrierState: Int(wq_hotdog_carrier_state().rawValue),
            hotdogStatus: wq_hotdog_status(),
            route: Int(route.rawValue)
        )
    }

    func setAccessRoute(_ route: Int) {
        if let value = WQAccessRoute(rawValue: Int(route)) {
            wq_set_access_route(value)
        }
    }

    func resetAccessState() {
        wq_hotdog_reset()
        var err: NSString?
        _ = wq_reset_access_cache(&err)
        NSLog("[AirCard] access state reset")
    }

    func setCarrierFolder(_ url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return wq_hotdog_set_carrier_url(url)
    }

    func accessLog() -> String {
        wq_log_text()
    }

    // MARK: - Wallet cards

    func scanCards() throws -> [WalletCard] {
        var err: NSString?
        guard let names = wq_list(Self.cardsRoot, &err) else {
            let reason = err as String? ?? "Cannot list Wallet cards"
            throw AirCardError.accessDenied("\(reason). If access is denied, choose a relay folder under On My iPhone in Settings.")
        }

        var hashes: [String] = []
        for name in names where name.hasSuffix(".pkpass") {
            let hash = String(name.dropLast(".pkpass".count))
            if !hash.isEmpty { hashes.append(hash) }
        }
        hashes.sort()

        var cards: [WalletCard] = []
        for hash in hashes {
            let dir = "\(Self.cardsRoot)/\(hash).pkpass"
            let json = readPassJSON(directory: dir)
            guard Self.isCardFace(passJSON: json, hasCardFaceAsset: hasCardFaceAsset(dir)) else { continue }
            let metadata = metadata(from: json)
            let name = metadata.name ?? "Wallet Card"
            let descriptionPart = (metadata.description != name) ? metadata.description : nil
            let detailParts = [descriptionPart, metadata.suffix].compactMap { $0 }.filter { !$0.isEmpty }
            let detail = detailParts.isEmpty ? "Hash \(String(hash.prefix(12)))…" : detailParts.joined(separator: " · ")
            cards.append(WalletCard(hash: hash, directory: dir, name: name, detail: detail))
        }
        return cards
    }

    private func readPassJSON(directory: String) -> [String: Any]? {
        guard let data = wq_read("\(directory)/pass.json", 256 * 1024, nil),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private func hasCardFaceAsset(_ directory: String) -> Bool {
        for leaf in Self.cardAssetNames {
            var st = stat()
            if wq_stat("\(directory)/\(leaf)", &st) { return true }
        }
        return false
    }

    /// Only payment and transit card faces are skinnable. Boarding passes,
    /// event tickets, coupons, generic passes and keys are filtered out.
    static func isCardFace(passJSON json: [String: Any]?, hasCardFaceAsset hasAsset: @autoclosure () -> Bool) -> Bool {
        guard let json = json else {
            return hasAsset()
        }
        // These styles are never Wallet card faces.
        let hardNonCardStyles = ["boardingPass", "eventTicket", "coupon"]
        if hardNonCardStyles.contains(where: { json[$0] != nil }) {
            return false
        }
        let passType = (json["passTypeIdentifier"] as? String)?.lowercased() ?? ""
        if passType.contains("key") || passType.contains("boarding") ||
            passType.contains("eventticket") || passType.contains("coupon") {
            return false
        }
        let paymentMarker = json["paymentInformation"] != nil ||
            json["primaryPaymentApplication"] != nil ||
            json["transitType"] != nil ||
            passType.contains("payment") ||
            passType.contains("transit") ||
            passType.contains("suica")
        if paymentMarker { return true }

        // Payment and transit cards carry the combined card-face artwork;
        // boarding passes, keys and generic passes use strip/thumbnail art.
        return hasAsset()
    }

    private func metadata(from json: [String: Any]?) -> (name: String?, description: String?, suffix: String?) {
        guard let json = json else { return (nil, nil, nil) }
        let organization = (json["organizationName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var suffix: String?
        if let payment = json["paymentInformation"] as? [String: Any],
           let raw = payment["primaryAccountNumberSuffix"] as? String, !raw.isEmpty {
            suffix = "••\(raw)"
        }
        return (organization?.isEmpty == false ? organization : description, description, suffix)
    }

    func cachedArtworkImage(for card: WalletCard, maxPixelSize: CGFloat = 0) -> UIImage? {
        let useThumbnail = maxPixelSize > 0
        let cache = useThumbnail ? thumbnailCache : artworkCache
        let key = (useThumbnail ? "\(card.hash)-\(Int(maxPixelSize))" : card.hash) as NSString
        return cache.object(forKey: key)
    }

    func artworkImage(for card: WalletCard, forceReload: Bool = false, maxPixelSize: CGFloat = 0) -> UIImage? {
        let useThumbnail = maxPixelSize > 0
        let cache = useThumbnail ? thumbnailCache : artworkCache
        let key = (useThumbnail ? "\(card.hash)-\(Int(maxPixelSize))" : card.hash) as NSString
        if !forceReload, let cached = cache.object(forKey: key) {
            return cached
        }
        for path in candidateArtworkPaths(for: card) {
            guard let data = wq_read(path, 16 * 1024 * 1024, nil) else { continue }
            if let image = Self.decodeImage(data: data, maxPixelSize: maxPixelSize) {
                cache.setObject(image, forKey: key)
                return image
            }
        }
        return nil
    }

    private func candidateArtworkPaths(for card: WalletCard) -> [String] {
        var paths: [String] = []
        let leaves = [
            "cardBackgroundCombined@3x.png",
            "cardBackgroundCombined@2x.png",
            "cardBackground@3x.png",
            "cardBackground@2x.png",
            "personalizedCardBackgroundCombined@3x.png",
            "personalizedCardBackgroundCombined@2x.png",
            "cardBackgroundCombined.pdf",
        ]
        for leaf in leaves {
            paths.append("\(card.directory)/\(leaf)")
        }
        // Some transit/built-in cards don't ship cardBackgroundCombined assets;
        // Wallet renders their original face into .cache / .pkcache instead.
        for ext in [".cache", ".pkcache"] {
            for leaf in ["FrontFace", "Preview", "PlaceHolder"] {
                paths.append("\(Self.cardsRoot)/\(card.hash)\(ext)/\(leaf)")
            }
        }
        for leaf in ["thumbnail@2x.png", "strip@2x.png"] {
            paths.append("\(card.directory)/\(leaf)")
        }
        return paths
    }

    private static func decodeImage(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        if maxPixelSize > 0, let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        if let image = UIImage(data: data) {
            return image
        }
        // Fallback for cards that only ship a PDF card face.
        if let provider = CGDataProvider(data: data as CFData),
           let document = CGPDFDocument(provider),
           let page = document.page(at: 1) {
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0 else { return nil }
            var renderSize = box.size
            if maxPixelSize > 0 {
                let longest = max(renderSize.width, renderSize.height)
                if longest > maxPixelSize {
                    let scale = maxPixelSize / longest
                    renderSize = CGSize(
                        width: max(1, (renderSize.width * scale).rounded()),
                        height: max(1, (renderSize.height * scale).rounded())
                    )
                }
            }
            let targetRect = CGRect(origin: .zero, size: renderSize)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            return UIGraphicsImageRenderer(
                size: renderSize,
                format: format
            ).image { context in
                context.cgContext.translateBy(x: 0, y: renderSize.height)
                context.cgContext.scaleBy(x: 1, y: -1)
                let transform = page.getDrawingTransform(.mediaBox, rect: targetRect, rotate: 0, preserveAspectRatio: true)
                context.cgContext.concatenate(transform)
                context.cgContext.drawPDFPage(page)
            }
        }
        return nil
    }

    func invalidateArtworkCache(for card: WalletCard) {
        artworkCache.removeObject(forKey: card.hash as NSString)
        thumbnailCache.removeAllObjects()
    }

    /// Writes the three Wallet artwork assets into `<hash>.pkpass` and removes
    /// the rendered face caches so Wallet rebuilds the card.
    func applySkin(to card: WalletCard, pngData: Data, pdfData: Data, progress: (String) -> Void) throws {
        // List the pass directory first so we verify access and record an
        // accurate pre-modification snapshot before writing any manifest.
        var listErr: NSString?
        guard let existingEntries = wq_list(card.directory, &listErr) else {
            throw AirCardError.accessDenied("Could not inspect card folder: \(listErr as String? ?? "access denied")")
        }
        let existingSet = Set(existingEntries)
        try ensureManifest(for: card, existingEntries: existingSet)

        let assets: [(String, Data)] = [
            ("cardBackgroundCombined@3x.png", pngData),
            ("cardBackgroundCombined@2x.png", pngData),
            ("cardBackgroundCombined.pdf", pdfData),
        ]

        for (leaf, data) in assets {
            progress("Writing \(leaf)…")
            let path = "\(card.directory)/\(leaf)"
            var err: NSString?
            let ok: Bool
            var existing = stat()
            if wq_stat(path, &existing) {
                ok = wq_write(path, data, &err)
            } else {
                ok = wq_create_file(path, data, &err)
            }
            if !ok {
                throw AirCardError.io("Could not write \(leaf): \(err as String? ?? "unknown error")")
            }
        }

        _ = try clearCardCaches(for: card, progress: progress)
        invalidateArtworkCache(for: card)
    }

    @discardableResult
    private func clearCardCaches(for card: WalletCard, progress: (String) -> Void) throws -> Int {
        var cleared = 0
        for ext in [".cache", ".pkcache"] {
            let cacheDir = "\(Self.cardsRoot)/\(card.hash)\(ext)"
            var dirStat = stat()
            guard wq_stat(cacheDir, &dirStat) else { continue }
            for leaf in Self.cardCacheFiles {
                let path = "\(cacheDir)/\(leaf)"
                var fileStat = stat()
                guard wq_stat(path, &fileStat) else { continue }
                progress("Clearing \(ext)/\(leaf)…")
                var err: NSString?
                if !wq_delete(path, &err) {
                    throw AirCardError.io("Could not clear Wallet cache \(leaf): \(err as String? ?? "unknown error")")
                }
                cleared += 1
            }
        }
        return cleared
    }

    // MARK: - Original artwork restore

    /// Whether AirCard has any backup or state record that allows restoring
    /// this card's original artwork.
    func canRestoreOriginal(for card: WalletCard) -> Bool {
        guard let manifest = loadManifest(for: card.hash) else { return false }
        let info = collectBackups(for: card.hash)
        return Self.cardAssetNames.allSatisfy { leaf in
            manifest.originalExisted[leaf] == false || !(info.assetBackups[leaf] ?? []).isEmpty
        }
    }

    func backupSummary() -> BackupSummary {
        let fm = FileManager.default
        let pathDescription = "Files → On My iPhone → AirCard → Backups"
        guard let units = try? fm.contentsOfDirectory(
            at: backupRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return BackupSummary(unitCount: 0, fileCount: 0, pathDescription: pathDescription)
        }
        var unitCount = 0
        var fileCount = 0
        for unit in units {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: unit.path, isDirectory: &isDir), isDir.boolValue else { continue }
            unitCount += 1
            if let enumerator = fm.enumerator(
                at: unit,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        fileCount += 1
                    }
                }
            }
        }
        return BackupSummary(unitCount: unitCount, fileCount: fileCount, pathDescription: pathDescription)
    }

    /// Restores the card's pre-AirCard artwork from the local backup folder
    /// and clears Wallet's rendered caches.
    func restoreOriginal(for card: WalletCard, progress: (String) -> Void) throws -> RestoreResult {
        guard let manifest = loadManifest(for: card.hash) else {
            throw AirCardError.io("A complete, valid original-state manifest is required. Existing backup files have been left untouched.")
        }
        let info = collectBackups(for: card.hash)
        var originals: [String: Data] = [:]
        for leaf in Self.cardAssetNames where manifest.originalExisted[leaf] == true {
            let backups = (info.assetBackups[leaf] ?? []).filter { $0.timestamp != nil }.sorted { lhs, rhs in
                let lDate = lhs.timestamp ?? .distantFuture
                let rDate = rhs.timestamp ?? .distantFuture
                if lDate != rDate { return lDate < rDate }
                return lhs.unit < rhs.unit
            }
            guard let url = backups.first?.url,
                  let data = try? Data(contentsOf: url), !data.isEmpty else {
                throw AirCardError.io("Original backup missing or unreadable for \(leaf). No artwork files have been changed.")
            }
            originals[leaf] = data
        }
        var restoredFiles: [String] = []
        var removedFiles: [String] = []
        for leaf in Self.cardAssetNames {
            let target = "\(card.directory)/\(leaf)"
            if let data = originals[leaf] {
                progress("Restoring \(leaf)…")
                try fastWrite(path: target, data: data)
                restoredFiles.append(leaf)
            } else if manifest.originalExisted[leaf] == false {
                var st = stat()
                if wq_stat(target, &st) {
                    progress("Removing \(leaf)…")
                    try fastRemove(path: target)
                    removedFiles.append(leaf)
                }
            }
        }

        progress("Clearing Wallet caches…")
        let cleared = try clearCardCaches(for: card, progress: progress)
        invalidateArtworkCache(for: card)
        return RestoreResult(restoredFiles: restoredFiles, removedFiles: removedFiles, clearedCaches: cleared)
    }

    private func ensureManifest(for card: WalletCard, existingEntries: Set<String>) throws {
        let url = manifestURL(for: card.hash)
        if FileManager.default.fileExists(atPath: url.path) {
            guard loadManifest(for: card.hash) != nil else {
                throw AirCardError.io("Original-state manifest is invalid. No artwork files have been changed.")
            }
            return
        }
        guard !collectBackups(for: card.hash).hasAny else {
            throw AirCardError.io("Existing backups have no valid original-state manifest. No artwork files have been changed.")
        }
        var existed: [String: Bool] = [:]
        for leaf in Self.cardAssetNames {
            existed[leaf] = existingEntries.contains(leaf)
        }
        let manifest = CardStateManifest(
            hash: card.hash,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            originalExisted: existed
        )
        try FileManager.default.createDirectory(at: manifestDirectoryURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: url, options: .atomic)
        guard loadManifest(for: card.hash) != nil else {
            throw AirCardError.io("Could not verify original-state manifest. No artwork files have been changed.")
        }
    }

    private func loadManifest(for hash: String) -> CardStateManifest? {
        let url = manifestURL(for: hash)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let manifest = try? JSONDecoder().decode(CardStateManifest.self, from: data),
              manifest.hash == hash,
              Set(manifest.originalExisted.keys) == Set(Self.cardAssetNames) else { return nil }
        return manifest
    }

    private func parseStamp(_ stamp: String) -> Date? {
        if stamp.count >= 19, let date = Self.stampFormatter.date(from: String(stamp.prefix(19))) {
            return date
        }
        if stamp.count >= 15, let date = Self.shortStampFormatter.date(from: String(stamp.prefix(15))) {
            return date
        }
        return nil
    }

    private func collectBackups(for hash: String) -> CardBackupInfo {
        let fm = FileManager.default
        guard let units = try? fm.contentsOfDirectory(
            at: backupRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return CardBackupInfo()
        }

        var info = CardBackupInfo()
        let cardMarker = "/Passes/Cards/\(hash)."

        for unit in units {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: unit.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let stamp = unit.lastPathComponent
            let date = parseStamp(stamp)
            guard let enumerator = fm.enumerator(
                at: unit,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            let resolvedUnitPath = unit.resolvingSymlinksInPath().path
            let prefix = resolvedUnitPath + "/"

            for case let fileURL as URL in enumerator {
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let resolvedFilePath = fileURL.resolvingSymlinksInPath().path
                guard resolvedFilePath.hasPrefix(prefix) else { continue }
                let relative = String(resolvedFilePath.dropFirst(prefix.count))
                guard let range = relative.range(of: cardMarker) else { continue }
                let tail = String(relative[range.upperBound...])
                let parts = tail.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }

                if let date = date { info.timestamps.append(date) }
                let container = parts[0]
                let leaf = parts[1]
                if container == "pkpass", Self.cardAssetNames.contains(leaf) {
                    info.assetBackups[leaf, default: []].append(
                        BackupFile(unit: stamp, url: fileURL, timestamp: date)
                    )
                }
            }
        }
        return info
    }

    // MARK: - Low-level helpers

    /// Fast overwrite without creating another backup (used when restoring
    /// original files from the backup store).
    private func fastWrite(path: String, data: Data) throws {
        let dir = (path as NSString).deletingLastPathComponent

        func openTarget() -> Int32 {
            path.withCString { pointer in
                open(pointer, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o644)
            }
        }

        var fd = openTarget()
        if fd < 0 && (errno == EPERM || errno == EACCES) {
            _ = wq_grant(dir)
            fd = openTarget()
        }
        if fd < 0 && (errno == EPERM || errno == EACCES) {
            _ = wq_grant(path)
            fd = openTarget()
        }
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw AirCardError.io("Could not write \((path as NSString).lastPathComponent): \(reason)")
        }

        var closeError: Int32 = 0
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                var written = 0
                while written < data.count {
                    let n = write(fd, base.advanced(by: written), data.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw AirCardError.io("Write failed: \(String(cString: strerror(errno)))")
                    }
                    if n == 0 {
                        throw AirCardError.io("Write failed: short write")
                    }
                    written += n
                }
            }
            if ftruncate(fd, off_t(data.count)) != 0 {
                throw AirCardError.io("Truncate failed: \(String(cString: strerror(errno)))")
            }
            if fsync(fd) != 0 {
                throw AirCardError.io("Sync failed: \(String(cString: strerror(errno)))")
            }
        } catch {
            close(fd)
            throw error
        }
        if close(fd) != 0 {
            closeError = errno
            throw AirCardError.io("Close failed: \(String(cString: strerror(closeError)))")
        }
    }

    private func fastRemove(path: String) throws {
        let dir = (path as NSString).deletingLastPathComponent

        func unlinkTarget() -> Int32 {
            path.withCString { unlink($0) }
        }

        var rc = unlinkTarget()
        if rc != 0 && (errno == EPERM || errno == EACCES) {
            _ = wq_grant(dir)
            rc = unlinkTarget()
        }
        if rc != 0 && (errno == EPERM || errno == EACCES) {
            _ = wq_grant(path)
            rc = unlinkTarget()
        }
        if rc != 0 && errno != ENOENT {
            throw AirCardError.io("Could not remove \((path as NSString).lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }
}
