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
    }

    @Published private(set) var access: PHAuthorizationStatus
    @Published private(set) var days: [Day] = []
    /// Photo id to the film it was developed in.
    @Published private(set) var ledger: [String: String]
    @Published var lookID: String {
        didSet { defaults.set(lookID, forKey: Keys.look) }
    }
    /// The ticked photos. Nothing is ticked until the user ticks it.
    @Published private(set) var ticked: Set<String> = []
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
    }

    func loadMore() {
        limit += 600
        reload()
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
        ticked.contains(asset.localIdentifier)
    }

    /// Every photo on the contact sheet, newest first.
    var photos: [PHAsset] { order }

    func has(_ id: String) -> Bool {
        order.contains { $0.localIdentifier == id }
    }

    var selected: [PHAsset] { order.filter(isSelected) }
    var selectedCount: Int { order.reduce(0) { $0 + (isSelected($1) ? 1 : 0) } }

    /// A photo to show the films on: the first one ticked, or the newest in the library.
    var sample: PHAsset? { order.first(where: isSelected) ?? order.first }

    func toggle(_ asset: PHAsset) {
        set(asset, selected: !isSelected(asset))
    }

    /// Ticks a day's photos that aren't developed yet, or unticks the whole day.
    func set(_ day: Day, selected: Bool) {
        for asset in day.assets where !selected || !isDeveloped(asset) { set(asset, selected: selected) }
    }

    func set(_ asset: PHAsset, selected: Bool) {
        guard !isBusy else { return }
        let id = asset.localIdentifier
        if selected {
            ticked.insert(id)
        } else {
            ticked.remove(id)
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
            await run(batch, recipe: recipe)
            job = nil
        }
    }

    /// Develops one photo right away, in any film. Used by the photo viewer.
    func develop(_ asset: PHAsset, in look: Look) {
        guard job == nil else { return }
        job = Task {
            await run([asset], recipe: Recipe(look: look.id))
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

    private func run(_ batch: [PHAsset], recipe: Recipe) async {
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
            // Developed photos leave the queue. One that couldn't be read, or was stopped short of, stays ticked.
            ticked.subtract(saved)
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
                ticked.formUnion(ids)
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
