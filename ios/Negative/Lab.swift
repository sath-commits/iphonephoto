import Photos
import SwiftUI

/// One day of photos on the contact sheet.
struct Day: Identifiable {
    let id: Date
    let assets: [PHAsset]
}

/// The lab: which photos are waiting, which film is loaded, and developing them in place.
@MainActor
final class Lab: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case developing(done: Int, total: Int)
        /// Photos is showing its "allow this app to modify" prompt.
        case saving
        case finished(count: Int, missed: Int, look: String)
        case failed(String)
    }

    private enum Keys {
        static let look = "look"
        static let ledger = "ledger"
        static let marker = "marker"
        static let token = "token"
    }

    @Published private(set) var access: PHAuthorizationStatus
    @Published private(set) var days: [Day] = []
    /// Photos that arrived since the last develop and haven't been developed. Selected by default.
    @Published private(set) var fresh: Set<String> = []
    /// Photo id to the film it was developed in.
    @Published private(set) var ledger: [String: String]
    @Published var lookID: String {
        didSet { defaults.set(lookID, forKey: Keys.look) }
    }
    @Published private(set) var skipped: Set<String> = []
    @Published private(set) var included: Set<String> = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hasMore = false
    @Published private(set) var canUndo = false

    private let defaults = UserDefaults.standard
    private var limit = 300
    private var order: [PHAsset] = []
    private var lastBatch: [String] = []
    private var job: Task<Void, Never>?
    private var observing = false

    override init() {
        let store = UserDefaults.standard
        access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        ledger = (store.dictionary(forKey: Keys.ledger) as? [String: String]) ?? [:]
        lookID = store.string(forKey: Keys.look) ?? Look.alpine.id
        super.init()
        if hasAccess { start() }
    }

    var hasAccess: Bool { access == .authorized || access == .limited }
    var look: Look { Look.named(lookID) }
    var isBusy: Bool { job != nil }

    func requestAccess() async {
        access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if hasAccess { start() }
    }

    private func start() {
        if !observing {
            PHPhotoLibrary.shared().register(self)
            observing = true
        }
        reload()
    }

    // MARK: The contact sheet

    func reload() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit + 1
        let result = PHAsset.fetchAssets(with: .image, options: options)

        var all: [PHAsset] = []
        all.reserveCapacity(min(result.count, limit))
        result.enumerateObjects { asset, index, stop in
            if index >= self.limit {
                stop.pointee = true
            } else if !asset.mediaSubtypes.contains(.photoScreenshot) {
                // Screenshots aren't photographs. Nobody wants them developed.
                all.append(asset)
            }
        }
        hasMore = result.count > limit
        order = all

        let calendar = Calendar.current
        var grouped: [Day] = []
        var current: Date?
        var bucket: [PHAsset] = []
        for asset in all {
            let day = calendar.startOfDay(for: asset.creationDate ?? .distantPast)
            if day != current {
                if let current, !bucket.isEmpty { grouped.append(Day(id: current, assets: bucket)) }
                current = day
                bucket = []
            }
            bucket.append(asset)
        }
        if let current, !bucket.isEmpty { grouped.append(Day(id: current, assets: bucket)) }
        days = grouped

        // What counts as new: taken or added since the last develop. On the very
        // first run there is no "last time", so it is the most recent day.
        var new = Set<String>()
        if let marker = defaults.object(forKey: Keys.marker) as? Date {
            let added = addedSinceLastDevelop()
            for asset in all where !isDeveloped(asset) {
                if (asset.creationDate ?? .distantPast) > marker || added.contains(asset.localIdentifier) {
                    new.insert(asset.localIdentifier)
                }
            }
        } else if let latest = grouped.first {
            for asset in latest.assets where !isDeveloped(asset) { new.insert(asset.localIdentifier) }
        }
        fresh = new
    }

    func loadMore() {
        limit += 600
        reload()
    }

    /// Photos added to the library since the last develop, whatever their capture
    /// date. This is what catches photos someone sent you from last week.
    private func addedSinceLastDevelop() -> Set<String> {
        guard access == .authorized,
              let data = defaults.data(forKey: Keys.token),
              let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: data),
              let changes = try? PHPhotoLibrary.shared().fetchPersistentChanges(since: token)
        else { return [] }
        var ids = Set<String>()
        for change in changes {
            if let details = try? change.changeDetails(for: PHObjectType.asset) {
                ids.formUnion(details.insertedLocalIdentifiers)
            }
        }
        return ids
    }

    private func rememberNow() {
        defaults.set(Date(), forKey: Keys.marker)
        if access == .authorized,
           let data = try? NSKeyedArchiver.archivedData(withRootObject: PHPhotoLibrary.shared().currentChangeToken, requiringSecureCoding: true) {
            defaults.set(data, forKey: Keys.token)
        }
    }

    // MARK: Selection

    /// The film this photo was developed in, if it still carries that edit.
    func developedLook(_ asset: PHAsset) -> Look? {
        guard asset.hasAdjustments, let id = ledger[asset.localIdentifier] else { return nil }
        return Look.named(id)
    }

    func isDeveloped(_ asset: PHAsset) -> Bool {
        asset.hasAdjustments && ledger[asset.localIdentifier] != nil
    }

    func isSelected(_ asset: PHAsset) -> Bool {
        let id = asset.localIdentifier
        if included.contains(id) { return true }
        return fresh.contains(id) && !skipped.contains(id)
    }

    /// Every photo on the contact sheet, newest first.
    var photos: [PHAsset] { order }

    func has(_ id: String) -> Bool {
        order.contains { $0.localIdentifier == id }
    }

    var selected: [PHAsset] { order.filter(isSelected) }
    var selectedCount: Int { order.reduce(0) { $0 + (isSelected($1) ? 1 : 0) } }

    /// A photo to show the films on: the first one waiting, or the newest in the library.
    var sample: PHAsset? { order.first(where: isSelected) ?? order.first }

    func toggle(_ asset: PHAsset) {
        set(asset, selected: !isSelected(asset))
    }

    func set(_ day: Day, selected: Bool) {
        for asset in day.assets { set(asset, selected: selected) }
    }

    func set(_ asset: PHAsset, selected: Bool) {
        guard !isBusy else { return }
        let id = asset.localIdentifier
        if selected {
            skipped.remove(id)
            if !fresh.contains(id) { included.insert(id) }
        } else {
            included.remove(id)
            if fresh.contains(id) { skipped.insert(id) }
        }
        settle()
    }

    /// Clears the last result message once the user moves on.
    private func settle() {
        switch phase {
        case .finished, .failed:
            phase = .idle
            canUndo = false
        default:
            break
        }
    }

    // MARK: Developing

    func develop() {
        guard job == nil else { return }
        let batch = selected
        guard !batch.isEmpty else { return }
        let recipe = Recipe(look: lookID)
        job = Task {
            await run(batch, recipe: recipe, isBatch: true)
            job = nil
        }
    }

    /// Develops one photo right away, in any film. Used by the photo viewer.
    func develop(_ asset: PHAsset, in look: Look) {
        guard job == nil else { return }
        job = Task {
            await run([asset], recipe: Recipe(look: look.id), isBatch: false)
            job = nil
        }
    }

    /// Notes a photo the camera just saved, so the lab knows it is already developed.
    func record(_ id: String, look: String) {
        ledger[id] = look
        defaults.set(ledger, forKey: Keys.ledger)
    }

    func stop() {
        job?.cancel()
    }

    /// - Parameter isBatch: True for the Develop button. A batch moves the
    ///   "since last time" line; a single photo from the viewer doesn't.
    private func run(_ batch: [PHAsset], recipe: Recipe, isBatch: Bool) async {
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }

        canUndo = false
        var saved: [String] = []
        var missed = 0
        var processed = 0
        var refusal: String?
        phase = .developing(done: 0, total: batch.count)

        // Photos asks for permission once per save. Rendered files wait on disk
        // until then, so very large batches are saved in parts.
        let size = 60
        for start in stride(from: 0, to: batch.count, by: size) {
            var edits: [(PHAsset, PHContentEditingOutput)] = []
            for asset in batch[start..<min(start + size, batch.count)] {
                if Task.isCancelled { break }
                do {
                    edits.append((asset, try await Developer.render(asset, recipe: recipe)))
                } catch {
                    missed += 1
                }
                processed += 1
                phase = .developing(done: processed, total: batch.count)
            }
            if Task.isCancelled || edits.isEmpty { break }

            phase = .saving
            let ready = edits
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for (asset, output) in ready {
                        PHAssetChangeRequest(for: asset).contentEditingOutput = output
                    }
                }
                saved += edits.map { $0.0.localIdentifier }
            } catch {
                refusal = saved.isEmpty ? "Nothing was changed." : "Stopped. The photos saved so far are developed."
                break
            }
        }

        if !saved.isEmpty {
            for id in saved { ledger[id] = recipe.look }
            defaults.set(ledger, forKey: Keys.ledger)
            lastBatch = saved
            if isBatch {
                rememberNow()
                skipped = []
                included = []
            } else {
                for id in saved {
                    skipped.remove(id)
                    included.remove(id)
                }
            }
            reload()
        }

        if let refusal {
            phase = .failed(refusal)
        } else if saved.isEmpty {
            phase = missed > 0 ? .failed("Those photos could not be read.") : .idle
        } else {
            phase = .finished(count: saved.count, missed: missed, look: Look.named(recipe.look).name)
            canUndo = true
        }
    }

    /// Puts the last batch back to the originals and selects it again.
    func undo() {
        guard job == nil, !lastBatch.isEmpty else { return }
        let ids = lastBatch
        job = Task {
            if await revert(ids) {
                included.formUnion(ids)
                lastBatch = []
            }
            job = nil
        }
    }

    func backToOriginal(_ asset: PHAsset) {
        guard job == nil else { return }
        let id = asset.localIdentifier
        job = Task {
            _ = await revert([id])
            job = nil
        }
    }

    private func revert(_ ids: [String]) async -> Bool {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                assets.enumerateObjects { asset, _, _ in
                    PHAssetChangeRequest(for: asset).revertAssetContentToOriginal()
                }
            }
        } catch {
            return false
        }
        for id in ids { ledger[id] = nil }
        defaults.set(ledger, forKey: Keys.ledger)
        phase = .idle
        canUndo = false
        reload()
        return true
    }
}

extension Lab: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            self.reload()
        }
    }
}
