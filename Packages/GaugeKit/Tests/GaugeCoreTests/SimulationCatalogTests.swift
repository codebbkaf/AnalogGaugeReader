import Foundation
import ImageIO
import Testing

@testable import GaugeCore

@Suite struct SimulationCatalogTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../AnalogGaugeReader/SimulationImages").standardized

    @Test func acceptsOnlyAllowedLicences() {
        for license in ["Public domain", "CC0", "CC BY 2.0", "CC BY-SA 4.0", "CC BY-SA 3.0 de"] {
            #expect(SimulationCatalog.isAllowedLicense(license), "\(license)")
        }
        for license in ["CC BY-NC 4.0", "CC BY-ND 2.0", "CC BY-NC-SA 3.0", "GFDL 1.2", "No restrictions", ""] {
            #expect(!SimulationCatalog.isAllowedLicense(license), "\(license)")
        }
    }

    @Test func catalogIsComplete() throws {
        let catalog = try SimulationCatalog.load(from: Self.folder)
        #expect(Set(catalog.images.map(\.id)).count == catalog.images.count, "ids are unique")

        for image in catalog.images {
            let url = Self.folder.appending(path: image.file)
            #expect(FileManager.default.fileExists(atPath: url.path), "\(image.id): \(image.file) missing")
            #expect(SimulationCatalog.isAllowedLicense(image.license), "\(image.id): \(image.license)")
            #expect(!image.author.trimmingCharacters(in: .whitespaces).isEmpty, "\(image.id): author")
            #expect(
                image.sourceURL == SimulationCatalog.syntheticSource
                    || image.sourceURL.hasPrefix("https://commons.wikimedia.org/wiki/File:"),
                "\(image.id): sourceURL \(image.sourceURL)")
            #expect(!image.verified, "\(image.id): answers wait for human confirmation")

            switch image.kind {
            case .gauge, .sevenSegment:
                #expect(image.answers.value != nil, "\(image.id): value")
                #expect(image.answers.unit != nil, "\(image.id): unit")
                #expect(image.answers.tolerance != nil, "\(image.id): tolerance")
            case .chart:
                #expect((image.answers.items?.count ?? 0) >= 2, "\(image.id): items")
            }
            if image.kind == .gauge {
                let low = try #require(image.answers.scaleMin, "\(image.id): scaleMin")
                let high = try #require(image.answers.scaleMax, "\(image.id): scaleMax")
                let value = try #require(image.answers.value)
                #expect(low < high && (low...high).contains(value), "\(image.id): scale")
            }
            if image.kind == .sevenSegment {
                #expect(image.answers.text != nil, "\(image.id): text")
            }

            // Longer side at most 1600 px.
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "\(image.id)")
            let properties = try #require(
                CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
            let height = try #require(properties[kCGImagePropertyPixelHeight] as? Int)
            #expect(max(width, height) <= 1600, "\(image.id): \(width)x\(height)")
        }
    }

    /// The folder is bundled as a folder reference. Every file in it must also be a membership
    /// exception of the synchronized `AnalogGaugeReader` group, or Xcode copies it a second time
    /// to the bundle root.
    @Test func everyFileIsExcludedFromTheSynchronizedGroup() throws {
        let project = Self.folder.appending(path: "../../AnalogGaugeReader.xcodeproj/project.pbxproj")
            .standardized
        let text = try String(contentsOf: project, encoding: .utf8)
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
            .filter { !$0.hasPrefix(".") }
        for file in files {
            // Xcode writes names with "-" in quotes when it saves the project; both forms are the same.
            let listed = text.contains("SimulationImages/\(file),") || text.contains("\"SimulationImages/\(file)\",")
            #expect(listed, "add SimulationImages/\(file) to membershipExceptions")
        }
    }

    @Test func catalogHasEnoughPhotosOfEachKind() throws {
        let images = try SimulationCatalog.load(from: Self.folder).images
        let gauges = images.filter { $0.kind == .gauge }
        let displays = images.filter { $0.kind == .sevenSegment }
        let charts = images.filter { $0.kind == .chart }
        #expect(gauges.count >= 12)
        #expect(displays.count >= 12)
        #expect(charts.count >= 8)
        #expect(displays.filter { $0.answers.text?.contains(".") == true }.count >= 3)
        #expect(displays.filter { $0.answers.text?.hasPrefix("-") == true }.count >= 2)
    }
}
