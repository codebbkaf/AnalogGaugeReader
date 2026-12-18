import CoreGraphics
import Foundation
import GaugeCore
import PhotosUI
import SwiftUI

/// A photo to analyse. Its pixels are already upright.
struct GaugePhoto: Identifiable, Hashable {
    let id = UUID()
    let image: CGImage

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum PhotoLoadingError: LocalizedError {
    case unavailable
    case unreadable

    var errorDescription: String? {
        switch self {
        case .unavailable: "無法取得這張照片。如果照片存放在 iCloud，請確認網路連線後再試一次。"
        case .unreadable: "這張照片已損壞，或格式不受支援。請選擇其他照片。"
        }
    }
}

extension GaugePhoto {
    static func load(from item: PhotosPickerItem) async throws -> GaugePhoto {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            throw PhotoLoadingError.unavailable
        }
        return try await load(from: data)
    }

    /// - Parameter data: A photo file. Its EXIF orientation is applied to the pixels.
    static func load(from data: Data) async throws -> GaugePhoto {
        GaugePhoto(image: try await decode(data))
    }

    @concurrent private nonisolated static func decode(_ data: Data) async throws -> CGImage {
        do {
            return try UprightImage.decode(data)
        } catch {
            throw PhotoLoadingError.unreadable
        }
    }
}
