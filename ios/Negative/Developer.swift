import CoreImage
import Photos

enum DevelopError: LocalizedError {
    case unreadable

    var errorDescription: String? { "That photo could not be read." }
}

/// Renders the film version of a library photo, ready to be saved back in place.
enum Developer {
    /// Builds the edit for one photo. Nothing in the library changes until the
    /// returned output is handed to a change request.
    static func render(_ asset: PHAsset, recipe: Recipe, engine: FilmEngine = .shared) async throws -> PHContentEditingOutput {
        let input = try await editingInput(for: asset)
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(
            formatIdentifier: Recipe.formatIdentifier,
            formatVersion: Recipe.formatVersion,
            data: try JSONEncoder().encode(recipe))

        let look = Look.named(recipe.look)

        // Live Photos: the still and every video frame go through the same look.
        if input.mediaSubtypes.contains(.photoLive), let live = PHLivePhotoEditingContext(livePhotoEditingInput: input) {
            live.frameProcessor = { frame, _ in
                // Grain has to move from frame to frame, or it reads as dirt on the lens.
                let seed: UInt32 = frame.type == .video ? UInt32(abs(Int(frame.time.seconds * 30)) % 9973) + 17 : 17
                return engine.develop(frame.image, look: look, adjust: recipe.adjust, seed: seed)
            }
            try await save(live, to: output)
            return output
        }

        guard let url = input.fullSizeImageURL,
              let source = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        else { throw DevelopError.unreadable }

        let film = self.film(from: source, recipe: recipe, engine: engine)
        try engine.writeJPEG(film, to: output.renderedContentURL)
        return output
    }

    /// The film version of a decoded photo, carrying the camera's metadata over.
    /// The pixels are upright after decoding, so the orientation tags are reset to match.
    static func film(from source: CIImage, recipe: Recipe, engine: FilmEngine = .shared) -> CIImage {
        var properties = source.properties
        properties[kCGImagePropertyOrientation as String] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return engine.develop(source, look: Look.named(recipe.look), adjust: recipe.adjust).settingProperties(properties)
    }

    /// Asks Photos for the editable original. If the photo was developed by this
    /// app before, that is the untouched original, not the earlier film version.
    private static func editingInput(for asset: PHAsset) async throws -> PHContentEditingInput {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            options.canHandleAdjustmentData = { $0.formatIdentifier == Recipe.formatIdentifier }
            asset.requestContentEditingInput(with: options) { input, info in
                if let input {
                    continuation.resume(returning: input)
                } else {
                    continuation.resume(throwing: (info[PHContentEditingInputErrorKey] as? Error) ?? DevelopError.unreadable)
                }
            }
        }
    }

    private static func save(_ live: PHLivePhotoEditingContext, to output: PHContentEditingOutput) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            live.saveLivePhoto(to: output, options: nil) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? DevelopError.unreadable)
                }
            }
        }
    }
}
