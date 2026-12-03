import CryptoKit
import Foundation
import Observation
import WebKit

struct AdBlockFilterGroupConfig: Equatable, Sendable {
    let abpvnEnabled: Bool
    let adGuardBaseEnabled: Bool
    let adGuardMobileEnabled: Bool
    let uBlockShieldEnabled: Bool
    let customListsHash: String

    init(
        abpvnEnabled: Bool,
        adGuardBaseEnabled: Bool = true,
        adGuardMobileEnabled: Bool,
        uBlockShieldEnabled: Bool,
        customListsHash: String = ""
    ) {
        self.abpvnEnabled = abpvnEnabled
        self.adGuardBaseEnabled = adGuardBaseEnabled
        self.adGuardMobileEnabled = adGuardMobileEnabled
        self.uBlockShieldEnabled = uBlockShieldEnabled
        self.customListsHash = customListsHash
    }
}

struct CosmeticPayload: Decodable, Sendable {
    let hideSelectors: [String]
    let proceduralCss: [[String]]
    let injectedScript: String
    let exceptions: [String]
    let generichide: Bool

    enum CodingKeys: String, CodingKey {
        case hideSelectors = "hide_selectors"
        case proceduralCss = "procedural_css"
        case injectedScript = "injected_script"
        case exceptions
        case generichide
    }
}

struct AdBlockFilterSourceDef: Sendable {
    let filename: String
    let remoteURL: URL?
}

struct AdBlockFilterGroupDef: Sendable {
    let id: String
    let sources: [AdBlockFilterSourceDef]
}

final class AdBlockEngineManager {
    static let shared = AdBlockEngineManager()

    static let filterGroups: [AdBlockFilterGroupDef] = [
        AdBlockFilterGroupDef(
            id: "abpvn",
            sources: [
                AdBlockFilterSourceDef(
                    filename: "abpvn_ublock.txt",
                    remoteURL: URL(string: "https://raw.githubusercontent.com/abpvn/abpvn/master/filter/abpvn_ublock.txt")
                ),
                AdBlockFilterSourceDef(
                    filename: "manga_vn_custom.txt",
                    remoteURL: nil
                ),
            ]
        ),
        AdBlockFilterGroupDef(
            id: "adguard_base",
            sources: [
                AdBlockFilterSourceDef(
                    filename: "adguard_base.txt",
                    remoteURL: URL(string: "https://filters.adtidy.org/extension/ublock/filters/2_optimized.txt")
                ),
            ]
        ),
        AdBlockFilterGroupDef(
            id: "adguard_mobile",
            sources: [
                AdBlockFilterSourceDef(
                    filename: "adguard_mobile.txt",
                    remoteURL: URL(string: "https://filters.adtidy.org/extension/ublock/filters/11.txt")
                ),
                AdBlockFilterSourceDef(
                    filename: "adguard_popups.txt",
                    remoteURL: URL(string: "https://filters.adtidy.org/extension/ublock/filters/19.txt")
                ),
            ]
        ),
        AdBlockFilterGroupDef(
            id: "ublock_shield",
            sources: [
                AdBlockFilterSourceDef(
                    filename: "ublock_filters.txt",
                    remoteURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt")
                ),
                AdBlockFilterSourceDef(
                    filename: "ublock_badware.txt",
                    remoteURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt")
                ),
                AdBlockFilterSourceDef(
                    filename: "ublock_quickfixes.txt",
                    remoteURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt")
                ),
            ]
        ),
    ]

    private let engineQueue = DispatchQueue(label: "com.truyentranslator.adblock.engine", qos: .utility)
    private let stateLock = NSLock()

    private var _isEngineReady: Bool = false
    private var _activeListCount: Int = 0
    private var _totalRawRuleLines: Int = 0
    private var _rulesRevision: Int = 0
    private var _isUpdating: Bool = false
    private var _loadedSignatureKey: String?
    private var _loadingSignatureKey: String?
    private var _pendingReadyCompletions: [String: [@Sendable () -> Void]] = [:]
    private var didCheckStaleUpdate: Bool = false

    private static let staleIntervalSeconds: TimeInterval = 48 * 3600

    private init() {}

    var isEngineReady: Bool {
        stateLock.withLock { _isEngineReady }
    }

    var activeListCount: Int {
        stateLock.withLock { _activeListCount }
    }

    var totalRawRuleLines: Int {
        stateLock.withLock { _totalRawRuleLines }
    }

    var rulesRevision: Int {
        stateLock.withLock { _rulesRevision }
    }

    var isUpdating: Bool {
        stateLock.withLock { _isUpdating }
    }

    // MARK: - Storage Paths

    private func engineBaseDir() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("AdBlockEngine", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func listsDir() -> URL {
        let dir = engineBaseDir().appendingPathComponent("lists", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadFilterText(filename: String) -> String? {
        let downloaded = listsDir().appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: downloaded.path),
           let text = try? String(contentsOf: downloaded, encoding: .utf8),
           !text.isEmpty {
            return text
        }

        let nsName = filename as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension

        if let subUrl = Bundle.main.url(forResource: stem, withExtension: ext, subdirectory: "AdBlockLists"),
           let text = try? String(contentsOf: subUrl, encoding: .utf8),
           !text.isEmpty {
            return text
        }
        if let rootUrl = Bundle.main.url(forResource: stem, withExtension: ext),
           let text = try? String(contentsOf: rootUrl, encoding: .utf8),
           !text.isEmpty {
            return text
        }
        return nil
    }

    func activeFilterGroups(
        abpvn: Bool,
        adGuardBase: Bool = true,
        adGuardMobile: Bool,
        uBlockShield: Bool
    ) -> [AdBlockFilterGroupDef] {
        Self.filterGroups.filter { group in
            switch group.id {
            case "abpvn": return abpvn
            case "adguard_base": return adGuardBase
            case "adguard_mobile": return adGuardMobile
            case "ublock_shield": return uBlockShield
            default: return false
            }
        }
    }

    func currentListsFingerprint(
        abpvn: Bool,
        adGuardBase: Bool = true,
        adGuardMobile: Bool,
        uBlockShield: Bool
    ) -> String {
        let groups = activeFilterGroups(
            abpvn: abpvn,
            adGuardBase: adGuardBase,
            adGuardMobile: adGuardMobile,
            uBlockShield: uBlockShield
        )
        var hasher = SHA256()
        for g in groups {
            hasher.update(data: Data(g.id.utf8))
            for src in g.sources {
                hasher.update(data: Data(src.filename.utf8))
                let downloaded = listsDir().appendingPathComponent(src.filename)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: downloaded.path),
                   let size = attrs[.size] as? NSNumber,
                   let mod = attrs[.modificationDate] as? Date {
                    hasher.update(data: Data("\(size.intValue)-\(Int(mod.timeIntervalSince1970))".utf8))
                } else {
                    hasher.update(data: Data("bundle".utf8))
                }
            }
        }
        let rev = stateLock.withLock { _rulesRevision }
        hasher.update(data: Data("rev:\(rev)".utf8))
        let digest = hasher.finalize()
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Engine Lifecycle (.dat Cache + Synchronous Queries)

    private struct CachedDatMetadata: Codable {
        let sig: String
        let datFilename: String
        let listCount: Int
        let ruleLines: Int
        let bundleVersion: String
    }

    private func datMetadataUrl() -> URL {
        engineBaseDir().appendingPathComponent("last_dat_info.json")
    }

    /// Attempts an instant synchronous load (~10ms) from a matching pre-built `.dat` snapshot
    /// so the very first navigation on launch already has all network + scriptlet rules active.
    @discardableResult
    func loadCachedDatSyncIfNeeded(
        abpvn: Bool,
        adGuardBase: Bool = true,
        adGuardMobile: Bool,
        uBlockShield: Bool
    ) -> Bool {
        let sig = currentListsFingerprint(
            abpvn: abpvn,
            adGuardBase: adGuardBase,
            adGuardMobile: adGuardMobile,
            uBlockShield: uBlockShield
        )
        let already = stateLock.withLock { _isEngineReady && _loadedSignatureKey == sig }
        if already { return true }

        let metaUrl = datMetadataUrl()
        let appVer = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
            + "-"
            + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
        guard let metaData = try? Data(contentsOf: metaUrl),
              let meta = try? JSONDecoder().decode(CachedDatMetadata.self, from: metaData),
              meta.sig == sig,
              meta.bundleVersion == appVer else {
            return false
        }

        let datUrl = engineBaseDir().appendingPathComponent(meta.datFilename)
        guard FileManager.default.fileExists(atPath: datUrl.path),
              let dat = try? Data(contentsOf: datUrl),
              !dat.isEmpty else {
            return false
        }

        let ok = dat.withUnsafeBytes { rawBuf -> Int32 in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return manga_adblock_load_dat(ptr, dat.count)
        }
        guard ok == 1 else { return false }

        stateLock.withLock {
            _isEngineReady = true
            _activeListCount = meta.listCount
            _totalRawRuleLines = meta.ruleLines
            _loadedSignatureKey = sig
        }
        return true
    }

    private enum EnsureEngineAction {
        case alreadyReady
        case waitInFlight
        case enqueueNew
    }

    func ensureEngineReady(
        abpvn: Bool,
        adGuardBase: Bool = true,
        adGuardMobile: Bool,
        uBlockShield: Bool,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let sig = currentListsFingerprint(
            abpvn: abpvn,
            adGuardBase: adGuardBase,
            adGuardMobile: adGuardMobile,
            uBlockShield: uBlockShield
        )
        let action: EnsureEngineAction = stateLock.withLock {
            if _isEngineReady && _loadedSignatureKey == sig {
                return .alreadyReady
            }
            if let completion {
                _pendingReadyCompletions[sig, default: []].append(completion)
            }
            if _loadingSignatureKey == sig {
                return .waitInFlight
            }
            _loadingSignatureKey = sig
            return .enqueueNew
        }

        switch action {
        case .alreadyReady:
            if let completion {
                DispatchQueue.main.async { completion() }
            }
            return
        case .waitInFlight:
            return
        case .enqueueNew:
            engineQueue.async { [weak self] in
                guard let self else { return }
                let stillReady = self.stateLock.withLock { self._isEngineReady && self._loadedSignatureKey == sig }
                if !stillReady {
                    self.loadOrBuildEngineSync(
                        abpvn: abpvn,
                        adGuardBase: adGuardBase,
                        adGuardMobile: adGuardMobile,
                        uBlockShield: uBlockShield,
                        signatureKey: sig
                    )
                }
                let callbacks: [@Sendable () -> Void] = self.stateLock.withLock {
                    if self._loadingSignatureKey == sig {
                        self._loadingSignatureKey = nil
                    }
                    return self._pendingReadyCompletions.removeValue(forKey: sig) ?? []
                }
                if !callbacks.isEmpty {
                    DispatchQueue.main.async {
                        for cb in callbacks {
                            cb()
                        }
                    }
                }
            }
        }
    }

    /// Synchronous setup helper primarily for deterministic unit tests and pre-warming.
    @discardableResult
    func loadOrBuildEngineSync(
        abpvn: Bool,
        adGuardBase: Bool = true,
        adGuardMobile: Bool,
        uBlockShield: Bool,
        signatureKey: String? = nil
    ) -> Bool {
        let sig = signatureKey ?? currentListsFingerprint(
            abpvn: abpvn,
            adGuardBase: adGuardBase,
            adGuardMobile: adGuardMobile,
            uBlockShield: uBlockShield
        )
        let groups = activeFilterGroups(
            abpvn: abpvn,
            adGuardBase: adGuardBase,
            adGuardMobile: adGuardMobile,
            uBlockShield: uBlockShield
        )

        var listCount = 0
        var ruleLines = 0
        var combinedSections: [String] = []
        var contentHash = SHA256()

        for g in groups {
            for src in g.sources {
                if let text = loadFilterText(filename: src.filename) {
                    listCount += 1
                    ruleLines += Self.countEffectiveRuleLines(text)
                    combinedSections.append(text)
                    contentHash.update(data: Data(src.filename.utf8))
                    contentHash.update(data: Data("\(text.utf8.count)".utf8))
                    contentHash.update(data: Data(text.prefix(512).utf8))
                    contentHash.update(data: Data(text.suffix(512).utf8))
                }
            }
        }

        let datHash = contentHash.finalize().prefix(6).map { String(format: "%02x", $0) }.joined()
        let baseDir = engineBaseDir()
        let datUrl = baseDir.appendingPathComponent("engine_\(datHash).dat")

        var loaded = false
        if FileManager.default.fileExists(atPath: datUrl.path),
           let dat = try? Data(contentsOf: datUrl),
           !dat.isEmpty {
            let ok = dat.withUnsafeBytes { rawBuf -> Int32 in
                guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return manga_adblock_load_dat(ptr, dat.count)
            }
            loaded = (ok == 1)
        }

        if !loaded {
            let joined = combinedSections.joined(separator: "\n")
            let ok = joined.withCString { ptr in
                manga_adblock_init_from_lists(ptr)
            }
            loaded = (ok == 1)

            if loaded && !combinedSections.isEmpty {
                var outLen: Int = 0
                if let bytesPtr = manga_adblock_serialize_dat(&outLen), outLen > 0 {
                    let blob = Data(bytes: bytesPtr, count: outLen)
                    manga_adblock_free_bytes(bytesPtr, outLen)
                    cleanupStaleDatFiles(exceptFilename: datUrl.lastPathComponent, in: baseDir)
                    try? blob.write(to: datUrl, options: .atomic)
                }
            }
        }

        if loaded && !combinedSections.isEmpty {
            let appVer = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
                + "-"
                + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
            let meta = CachedDatMetadata(
                sig: sig,
                datFilename: datUrl.lastPathComponent,
                listCount: listCount,
                ruleLines: ruleLines,
                bundleVersion: appVer
            )
            if let metaData = try? JSONEncoder().encode(meta) {
                try? metaData.write(to: datMetadataUrl(), options: .atomic)
            }
        }

        stateLock.withLock {
            _isEngineReady = loaded
            _activeListCount = listCount
            _totalRawRuleLines = ruleLines
            _loadedSignatureKey = sig
        }
        return loaded
    }

    private func cleanupStaleDatFiles(exceptFilename: String, in dir: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("engine_") && item.pathExtension == "dat" {
            if item.lastPathComponent != exceptFilename {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    private static func countEffectiveRuleLines(_ text: String) -> Int {
        var count = 0
        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && !trimmed.hasPrefix("!") && !trimmed.hasPrefix("[") {
                count += 1
            }
        }
        return count
    }

    // MARK: - Runtime Queries (Thread-Safe via Rust RwLock)

    func shouldBlockRequest(url: String, sourceUrl: String, resourceType: String) -> Bool {
        guard isEngineReady else { return false }
        return url.withCString { uPtr in
            sourceUrl.withCString { sPtr in
                resourceType.withCString { tPtr in
                    manga_adblock_check_request(uPtr, sPtr, tPtr) == 1
                }
            }
        }
    }

    func shouldBlockNavigation(url: URL, sourceUrl: URL?, isNewWindow: Bool, isMainFrame: Bool) -> Bool {
        guard isEngineReady else { return false }
        let targetStr = url.absoluteString
        let sourceStr = sourceUrl?.absoluteString ?? ""
        let targetHost = (url.host ?? "").lowercased()
        let sourceHost = (sourceUrl?.host ?? "").lowercased()
        let isCrossOrigin = !sourceHost.isEmpty
            && !targetHost.isEmpty
            && AdBlockRules.registrableDomain(for: sourceHost) != AdBlockRules.registrableDomain(for: targetHost)

        if isNewWindow || isCrossOrigin {
            if shouldBlockRequest(url: targetStr, sourceUrl: sourceStr, resourceType: "popup") {
                return true
            }
        }
        let reqType = isMainFrame ? "document" : "sub_frame"
        return shouldBlockRequest(url: targetStr, sourceUrl: sourceStr, resourceType: reqType)
    }

    func cosmeticResources(for url: String) -> CosmeticPayload? {
        guard isEngineReady else { return nil }
        let rawPtr: UnsafeMutablePointer<CChar>? = url.withCString { ptr in
            manga_adblock_url_cosmetic_resources(ptr)
        }
        guard let rawPtr else { return nil }
        defer { manga_adblock_free_string(rawPtr) }
        let jsonStr = String(cString: rawPtr)
        guard let data = jsonStr.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CosmeticPayload.self, from: data)
    }

    func hiddenClassIdSelectors(classes: [String], ids: [String], exceptions: [String]) -> [String] {
        guard isEngineReady else { return [] }
        guard !classes.isEmpty || !ids.isEmpty else { return [] }
        guard let classesData = try? JSONSerialization.data(withJSONObject: classes),
              let idsData = try? JSONSerialization.data(withJSONObject: ids),
              let excData = try? JSONSerialization.data(withJSONObject: exceptions),
              let classesStr = String(data: classesData, encoding: .utf8),
              let idsStr = String(data: idsData, encoding: .utf8),
              let excStr = String(data: excData, encoding: .utf8) else {
            return []
        }

        let resPtr: UnsafeMutablePointer<CChar>? = classesStr.withCString { cPtr in
            idsStr.withCString { iPtr in
                excStr.withCString { ePtr in
                    manga_adblock_hidden_class_id_selectors(cPtr, iPtr, ePtr)
                }
            }
        }
        guard let resPtr else { return [] }
        defer { manga_adblock_free_string(resPtr) }
        let outStr = String(cString: resPtr)
        guard let outData = outStr.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: outData) as? [String] else {
            return []
        }
        return parsed
    }

    // MARK: - WKContentRuleList Shards & Resilient Compilation

    /// Converts an entire filter group (`abpvn`, `adguard_mobile`, `ublock_shield`) into
    /// Safari Content Blocker JSON shard strings using `adblock-rust`.
    func buildContentBlockingShards(forGroupId groupId: String, maxRulesPerShard: Int = 35_000) -> (fingerprint: String, shards: [String]) {
        guard let group = Self.filterGroups.first(where: { $0.id == groupId }) else {
            return ("empty", [])
        }
        var parts: [String] = []
        var hasher = SHA256()
        for src in group.sources {
            if let text = loadFilterText(filename: src.filename) {
                parts.append(text)
                hasher.update(data: Data(src.filename.utf8))
                hasher.update(data: Data("\(text.utf8.count)".utf8))
                hasher.update(data: Data(text.prefix(512).utf8))
                hasher.update(data: Data(text.suffix(512).utf8))
            }
        }
        guard !parts.isEmpty else { return ("empty", []) }
        let combined = parts.joined(separator: "\n")
        let fp = hasher.finalize().prefix(4).map { String(format: "%02x", $0) }.joined()

        let jsonPtr: UnsafeMutablePointer<CChar>? = combined.withCString { ptr in
            manga_adblock_convert_to_content_blocking(ptr, Int32(maxRulesPerShard))
        }
        guard let jsonPtr else { return (fp, []) }
        defer { manga_adblock_free_string(jsonPtr) }
        let rawJson = String(cString: jsonPtr)
        guard let data = rawJson.data(using: .utf8),
              let shards = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return (fp, [])
        }
        return (fp, shards)
    }

    /// Compiles and caches all WebKit `WKContentRuleList` shards for a filter group.
    /// Automatically splits & isolates any invalid regex rule if `WKContentRuleListStore` rejects a shard.
    func compileRuleLists(
        forGroupId groupId: String,
        store: WKContentRuleListStore,
        generationCheck: @escaping @Sendable () -> Bool,
        onCompiled: @escaping @MainActor (WKContentRuleList) -> Void
    ) {
        engineQueue.async { [weak self] in
            guard let self, generationCheck() else { return }
            let (fp, shards) = self.buildContentBlockingShards(forGroupId: groupId)
            guard !shards.isEmpty else { return }

            let validIdentifiers = Set((0..<shards.count).map { "TruyenRustNetCB_\(groupId)_\(fp)_\($0)" })
            Task { @MainActor in
                self.purgeStaleRuleLists(store: store, groupId: groupId, keepingIdentifiers: validIdentifiers)
            }

            for (idx, shardJson) in shards.enumerated() {
                guard generationCheck() else { return }
                let identifier = "TruyenRustNetCB_\(groupId)_\(fp)_\(idx)"
                Task { @MainActor in
                    guard generationCheck() else { return }
                    if let cached = await self.lookupRuleList(store: store, identifier: identifier) {
                        if generationCheck() {
                            onCompiled(cached)
                        }
                        return
                    }
                    guard generationCheck() else { return }
                    if let direct = await self.compileSingleShard(store: store, identifier: identifier, json: shardJson) {
                        if generationCheck() {
                            onCompiled(direct)
                        }
                        return
                    }
                    // Self-healing fallback: bisect rules in this shard to skip any edge-case WebKit error.
                    guard let healedJson = await self.healShardJson(store: store, rawJson: shardJson, identifierPrefix: identifier),
                          let healedList = await self.compileSingleShard(store: store, identifier: identifier, json: healedJson) else {
                        return
                    }
                    if generationCheck() {
                        onCompiled(healedList)
                    }
                }
            }
        }
    }

    @MainActor
    private func lookupRuleList(store: WKContentRuleListStore, identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { cont in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                cont.resume(returning: list)
            }
        }
    }

    @MainActor
    private func compileSingleShard(store: WKContentRuleListStore, identifier: String, json: String) async -> WKContentRuleList? {
        await withCheckedContinuation { cont in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let error {
                    NSLog("AdBlock \(identifier) compile warning: \(error.localizedDescription)")
                }
                cont.resume(returning: list)
            }
        }
    }

    @MainActor
    func purgeLegacyRuleLists(store: WKContentRuleListStore) {
        purgeStaleRuleLists(store: store, groupId: nil, keepingIdentifiers: [])
    }

    @MainActor
    func purgeStaleRuleLists(
        store: WKContentRuleListStore,
        groupId: String? = nil,
        keepingIdentifiers: Set<String>
    ) {
        store.getAvailableContentRuleListIdentifiers { identifiers in
            guard let identifiers, !identifiers.isEmpty else { return }
            for id in identifiers {
                if id.hasPrefix("TruyenRustCB_") {
                    store.removeContentRuleList(forIdentifier: id) { _ in }
                    continue
                }
                if let groupId {
                    let groupPrefix = "TruyenRustNetCB_\(groupId)_"
                    if id.hasPrefix(groupPrefix) && !keepingIdentifiers.contains(id) {
                        store.removeContentRuleList(forIdentifier: id) { _ in }
                    }
                } else if id.hasPrefix("TruyenRustNetCB_") && !keepingIdentifiers.isEmpty && !keepingIdentifiers.contains(id) {
                    store.removeContentRuleList(forIdentifier: id) { _ in }
                }
            }
        }
    }

    @MainActor
    private func removeRuleList(store: WKContentRuleListStore, identifier: String) async {
        await withCheckedContinuation { cont in
            store.removeContentRuleList(forIdentifier: identifier) { _ in
                cont.resume()
            }
        }
    }

    @MainActor
    private func healShardJson(store: WKContentRuleListStore, rawJson: String, identifierPrefix: String) async -> String? {
        guard let data = rawJson.data(using: .utf8),
              let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !rules.isEmpty else {
            return nil
        }

        // Separate ignore-previous-rules so exceptions can stay cleanly at the end after bisection.
        var normal: [[String: Any]] = []
        var ignores: [[String: Any]] = []
        for r in rules {
            if let action = r["action"] as? [String: Any],
               let typ = action["type"] as? String,
               typ == "ignore-previous-rules" {
                ignores.append(r)
            } else {
                normal.append(r)
            }
        }

        var seq = 0
        func filterValid(_ slice: ArraySlice<[String: Any]>) async -> [[String: Any]] {
            guard !slice.isEmpty else { return [] }
            let arr = Array(slice)
            guard let jsonData = try? JSONSerialization.data(withJSONObject: arr),
                  let jsonStr = String(data: jsonData, encoding: .utf8) else {
                return []
            }
            seq += 1
            let tempId = "\(identifierPrefix)_probe_\(seq)"
            let compiled = await compileSingleShard(store: store, identifier: tempId, json: jsonStr)
            await removeRuleList(store: store, identifier: tempId)
            if compiled != nil {
                return arr
            }
            if arr.count == 1 {
                return []
            }
            let mid = arr.count / 2
            let left = await filterValid(slice.prefix(mid))
            let right = await filterValid(slice.suffix(arr.count - mid))
            return left + right
        }

        let validNormal = await filterValid(normal[...])
        let validIgnores = ignores.isEmpty ? [] : await filterValid(ignores[...])
        let combined = validNormal + validIgnores
        guard !combined.isEmpty,
              let finalData = try? JSONSerialization.data(withJSONObject: combined),
              let finalStr = String(data: finalData, encoding: .utf8) else {
            return nil
        }
        return finalStr
    }

    // MARK: - Online Auto-Updater

    func updateIfStaleInBackground(lastUpdatedAt: Date?, onUpdated: (@Sendable () -> Void)? = nil) {
        let shouldStart: Bool = stateLock.withLock {
            if didCheckStaleUpdate || _isUpdating {
                return false
            }
            didCheckStaleUpdate = true
            if let last = lastUpdatedAt {
                return Date().timeIntervalSince(last) >= Self.staleIntervalSeconds
            }
            return true
        }
        guard shouldStart else { return }

        Task.detached(priority: .utility) {
            let result = await self.updateFilterListsOnline()
            if result.updatedCount > 0, let onUpdated {
                await MainActor.run {
                    onUpdated()
                }
            }
        }
    }

    func updateFilterListsOnline() async -> (updatedCount: Int, totalRules: Int, errorMessage: String?) {
        let alreadyUpdating = stateLock.withLock {
            if _isUpdating { return true }
            _isUpdating = true
            return false
        }
        if alreadyUpdating {
            return (0, totalRawRuleLines, "Đang cập nhật...")
        }
        defer {
            stateLock.withLock { _isUpdating = false }
        }

        let sources = Self.filterGroups.flatMap(\.sources).filter { $0.remoteURL != nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)

        var updatedCount = 0
        var lastError: String?

        await withTaskGroup(of: (String, String?, String?).self) { group in
            for src in sources {
                guard let url = src.remoteURL else { continue }
                group.addTask {
                    do {
                        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
                        let (data, response) = try await session.data(for: req)
                        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                            return (src.filename, nil, "HTTP \(code)")
                        }
                        guard let text = String(data: data, encoding: .utf8) else {
                            return (src.filename, nil, "Không đọc được UTF-8")
                        }
                        let headLower = text.prefix(200).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if headLower.hasPrefix("<html") || headLower.hasPrefix("<!doctype") {
                            return (src.filename, nil, "Nội dung HTML không hợp lệ")
                        }
                        let effective = Self.countEffectiveRuleLines(text)
                        guard effective >= 50 else {
                            return (src.filename, nil, "Quá ít luật (\(effective))")
                        }
                        return (src.filename, text, nil)
                    } catch {
                        return (src.filename, nil, error.localizedDescription)
                    }
                }
            }

            let targetDir = listsDir()
            for await (filename, textOpt, errOpt) in group {
                if let text = textOpt {
                    let dest = targetDir.appendingPathComponent(filename)
                    do {
                        try text.write(to: dest, atomically: true, encoding: .utf8)
                        updatedCount += 1
                    } catch {
                        lastError = error.localizedDescription
                    }
                } else if let errOpt {
                    lastError = errOpt
                }
            }
        }

        if updatedCount > 0 {
            let now = Date()
            await MainActor.run {
                AppSettingsStore.shared.adBlockLastUpdatedAt = now
            }
            stateLock.withLock {
                _rulesRevision += 1
            }
            let s = await MainActor.run {
                (
                    AppSettingsStore.shared.abpvnEnabled,
                    AppSettingsStore.shared.adGuardBaseEnabled,
                    AppSettingsStore.shared.adGuardMobileEnabled,
                    AppSettingsStore.shared.uBlockShieldEnabled
                )
            }
            await withCheckedContinuation { cont in
                engineQueue.async {
                    self.loadOrBuildEngineSync(
                        abpvn: s.0,
                        adGuardBase: s.1,
                        adGuardMobile: s.2,
                        uBlockShield: s.3
                    )
                    cont.resume()
                }
            }
        }

        return (updatedCount, totalRawRuleLines, updatedCount > 0 ? nil : lastError)
    }
}
