import CoreGraphics
import Foundation
import GaugeCore

/// The photos that MCP tools can name with `image_id`: the task photos of `catalog.json` and the
/// photos the user picked in the app.
///
/// The tools only ever see the id; the correct answers in the catalog are never returned.
public actor GaugeImageLibrary {
    public enum LibraryError: Error, Equatable, Sendable, CustomStringConvertible {
        case unknownImage(String)
        case unreadableImage(String)

        public var description: String {
            switch self {
            case .unknownImage(let id):
                "找不到照片 image_id「\(id)」。Unknown image_id '\(id)': use an id from the task list."
            case .unreadableImage(let id):
                "照片「\(id)」無法解碼。The photo '\(id)' could not be decoded."
            }
        }
    }

    private let catalogFolder: URL?
    private let catalogFiles: [String: String]
    private let catalogKinds: [String: SimulationImage.Kind]
    private var userPhotos: [String: Data] = [:]
    private var nextUserNumber = 1

    /// - Parameter catalogFolder: The `SimulationImages` folder with `catalog.json`, or `nil` for
    ///   user photos only.
    public init(catalogFolder: URL?) throws {
        self.catalogFolder = catalogFolder
        if let catalogFolder {
            let catalog = try SimulationCatalog.load(from: catalogFolder)
            catalogFiles = Dictionary(
                catalog.images.map { ($0.id, $0.file) }, uniquingKeysWith: { first, _ in first })
            catalogKinds = Dictionary(
                catalog.images.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        } else {
            catalogFiles = [:]
            catalogKinds = [:]
        }
    }

    /// What a catalog photo shows; `nil` for user photos and unknown ids.
    public func kind(for id: String) -> SimulationImage.Kind? { catalogKinds[id] }

    /// The ids of the catalog photos, sorted.
    public var catalogIDs: [String] { catalogFiles.keys.sorted() }

    /// Makes a photo the user picked available to the tools.
    ///
    /// - Parameter data: The photo file as picked (JPEG, HEIC, PNG ...).
    /// - Returns: Its new id, `user-1`, `user-2` ...
    @discardableResult
    public func addUserPhoto(_ data: Data) -> String {
        let id = "user-\(nextUserNumber)"
        nextUserNumber += 1
        userPhotos[id] = data
        return id
    }

    public func removeUserPhoto(_ id: String) {
        userPhotos[id] = nil
    }

    /// The photo file of `id`.
    public func data(for id: String) throws -> Data {
        if let data = userPhotos[id] { return data }
        guard let file = catalogFiles[id], let catalogFolder else {
            throw LibraryError.unknownImage(id)
        }
        do {
            return try Data(contentsOf: catalogFolder.appending(path: file))
        } catch {
            throw LibraryError.unreadableImage(id)
        }
    }

    /// The upright image of `id` (EXIF orientation applied, longer side at most 3072 px).
    public func image(for id: String) throws -> CGImage {
        let data = try data(for: id)
        do {
            return try UprightImage.decode(data)
        } catch {
            throw LibraryError.unreadableImage(id)
        }
    }
}
