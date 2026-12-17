import Foundation
import UIKit
import Photos

/// Recent photos for the photo strip (needs full read access).
@MainActor
final class RecentPhotosStore: ObservableObject {
    enum Access {
        case notDetermined
        case full
        case limited
        case denied
    }

    struct RecentPhoto: Identifiable {
        var id: String { asset.localIdentifier }
        var asset: PHAsset
    }

    @Published private(set) var access: Access = .notDetermined
    @Published private(set) var photos: [RecentPhoto] = []

    private let imageManager = PHCachingImageManager()

    init() {
        refreshStatus()
    }

    func refreshStatus() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        access = RecentPhotosStore.map(status)
        if access == .full {
            loadRecent()
        } else {
            photos = []
        }
    }

    func requestAccess() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async {
                self.access = RecentPhotosStore.map(status)
                if self.access == .full {
                    self.loadRecent()
                }
            }
        }
    }

    static func map(_ status: PHAuthorizationStatus) -> Access {
        switch status {
        case .authorized: return .full
        case .limited: return .limited
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    private func loadRecent() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 40
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var list: [RecentPhoto] = []
        result.enumerateObjects { asset, _, _ in
            list.append(RecentPhoto(asset: asset))
        }
        photos = list
    }

    /// Small square thumbnail for the strip.
    func thumbnail(for asset: PHAsset, side: CGFloat, completion: @escaping (UIImage?) -> Void) {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let scale: CGFloat = 3 // iPhone Pro screens are 3x
        let size = CGSize(width: side * scale, height: side * scale)
        imageManager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
            completion(image)
        }
    }

    /// Larger version (max ~1024 px) used as the img2img input.
    /// The original file data (to read a prompt saved inside it). nil if unavailable.
    func originalData(for asset: PHAsset, completion: @escaping (Data?) -> Void) {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .original
        imageManager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
            DispatchQueue.main.async { completion(data) }
        }
    }

    func fullImage(for asset: PHAsset, completion: @escaping (UIImage?) -> Void) {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        // Full resolution for editing (up to 2048 px; the working size is chosen later).
        let size = CGSize(width: 2048, height: 2048)
        imageManager.requestImage(for: asset, targetSize: size, contentMode: .aspectFit, options: options) { image, _ in
            DispatchQueue.main.async {
                completion(image)
            }
        }
    }
}

/// Saves images to the photo library using add-only permission.
enum PhotoSaver {
    static func save(fileURL: URL, completion: @escaping (Bool, String) -> Void) {
        // Still the quick preview: wait for the full file (at most 2 minutes).
        if FullFiles.isPending(fileURL.lastPathComponent) {
            let started = Date()
            func retry() {
                if FullFiles.isPending(fileURL.lastPathComponent) && Date().timeIntervalSince(started) < 120 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { retry() }
                } else {
                    FullFiles.done(fileURL.lastPathComponent)
                    save(fileURL: fileURL, completion: completion)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { retry() }
            return
        }
        // A chat picture the person saved is kept when its chat is deleted.
        ChatPictureKeep.mark(fileURL.lastPathComponent)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    completion(false, "Allow Mace it AI to add photos in Settings › Privacy › Photos.")
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }, completionHandler: { success, error in
                DispatchQueue.main.async {
                    if success {
                        completion(true, "Saved to Photos")
                    } else {
                        completion(false, error?.localizedDescription ?? "Could not save the image.")
                    }
                }
            })
        }
    }
}

extension UIImage {
    /// Returns an upright copy no larger than maxSide (fixes camera rotation).
    func normalizedForGeneration(maxSide: CGFloat = 1024) -> UIImage {
        let longest = max(size.width, size.height)
        let scaleFactor = longest > maxSide ? maxSide / longest : 1.0
        let target = CGSize(width: max(1, (size.width * scaleFactor).rounded()),
                            height: max(1, (size.height * scaleFactor).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
