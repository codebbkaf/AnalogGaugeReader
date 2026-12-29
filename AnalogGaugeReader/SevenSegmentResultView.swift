import GaugeCore
import SwiftUI

/// Reads the number on a seven-segment display and shows it with the character boxes.
struct SevenSegmentResultView: View {
    let photo: GaugePhoto
    let chooseAnother: () -> Void
    @State private var model = SevenSegmentModel()
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        // Side by side on a phone in landscape, to leave room for the result.
        let isCompact = verticalSizeClass == .compact
        let layout = isCompact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            : AnyLayout(VStackLayout(spacing: 16))
        ScrollView {
            layout {
                VStack(spacing: 8) {
                    BoxedPhotoView(image: photo.image, characters: characters)
                        .frame(maxWidth: .infinity, maxHeight: isCompact ? 200 : 320)
                    if let closeUp {
                        BoxedPhotoView(image: closeUp.image, characters: closeUp.characters)
                            .frame(maxWidth: .infinity, maxHeight: 160)
                        note("顯示器放大")
                    }
                }
                VStack(spacing: 12) {
                    resultCard
                    modelCard
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: isCompact ? 800 : 480)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: chooseAnother) { Text("重新選擇").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .frame(maxWidth: 480)
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .navigationTitle("七段顯示器")
        .navigationBarTitleDisplayMode(.inline)
        // Not `onAppear`: 重新選擇 shows the next photo in this same view.
        .task(id: photo.id) { model.read(photo.image) }
        .onDisappear { model.release() }
    }

    /// The characters of every line found, so that the user sees what was dropped from the value.
    private var characters: [SevenSegmentCharacter] {
        guard case .finished(let reading, _) = model.state else { return [] }
        return reading.lines.flatMap(\.characters)
    }

    /// The part of the photo around the characters, when they are too small to see in the photo.
    private var closeUp: (image: CGImage, characters: [SevenSegmentCharacter])? {
        let characters = characters
        guard let first = characters.first else { return nil }
        let bounds = characters.dropFirst().reduce(first.box) { $0.union($1.box) }
        let size = CGSize(width: photo.image.width, height: photo.image.height)
        guard bounds.width < size.width * 0.4 else { return nil }
        let margin = max(bounds.height * 0.6, 8)
        let area = bounds.insetBy(dx: -margin, dy: -margin).integral
            .intersection(CGRect(origin: .zero, size: size))
        guard !area.isEmpty, let image = photo.image.cropping(to: area) else { return nil }
        return (image, characters.map {
            var moved = $0
            moved.box = $0.box.offsetBy(dx: -area.minX, dy: -area.minY)
            return moved
        })
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("讀值").font(.headline)
            switch model.state {
            case .idle, .reading:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("辨識中…").foregroundStyle(.secondary)
                }
            case .finished(let reading, let duration):
                result(reading)
                note("辨識 \((duration / .seconds(1)).formatted(.number.precision(.fractionLength(2)))) 秒")
            case .failed(let error):
                Label("無法執行", systemImage: "exclamationmark.circle").font(.title3.bold())
                note(Self.explanation(of: error))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func result(_ reading: SevenSegmentReading) -> some View {
        if let index = reading.mainLineIndex, !reading.lines[index].text.isEmpty {
            let line = reading.lines[index]
            // The text as displayed, so that a leading minus, a decimal point and zeros stay.
            Text(line.text)
                .font(.system(size: 56, weight: .bold, design: .monospaced))
                .minimumScaleFactor(0.4)
                .lineLimit(1)
                .accessibilityLabel("讀值 \(line.text)")
            if reading.lines.count > 1 {
                note("顯示器上共有 \(reading.lines.count) 行，這是字最大的一行：\(reading.text.replacing("\n", with: "、"))")
            }
            note("信心：\(reading.confidence.formatted(.percent.precision(.fractionLength(0))))")
            if reading.confidence < SevenSegmentModelInfo.lowConfidence || line.value == nil {
                Label("信心偏低，請對照照片確認數字、小數點與負號。", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        } else {
            Label("讀不到數值", systemImage: "exclamationmark.circle").font(.title3.bold())
            note("照片中找不到七段顯示器的數字。請靠近一點、正對顯示器再拍一次。")
        }
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SevenSegmentModelInfo.name).font(.headline)
            note(SevenSegmentModelInfo.detail)
            note(SevenSegmentModelInfo.resources)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }

    private static func explanation(of error: any Error) -> String {
        switch error {
        case is SevenSegmentDetector.DetectorError: "App 內建的七段顯示器模型無法使用。請重新安裝 App。"
        default: "發生錯誤：\(error.localizedDescription)"
        }
    }
}

/// The photo with a box and the class around every detected character.
private struct BoxedPhotoView: View {
    let image: CGImage
    let characters: [SevenSegmentCharacter]

    var body: some View {
        Image(image, scale: 1, label: Text("所選的七段顯示器照片"))
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geometry in
                    let scale = geometry.size.width / CGFloat(max(1, image.width))
                    ForEach(Array(characters.enumerated()), id: \.offset) { _, character in
                        let box = CGRect(
                            x: character.box.minX * scale, y: character.box.minY * scale,
                            width: max(4, character.box.width * scale),
                            height: max(4, character.box.height * scale))
                        Rectangle()
                            .stroke(Self.colour(of: character.symbol), lineWidth: 2)
                            .frame(width: box.width, height: box.height)
                            .overlay(alignment: .topLeading) {
                                Text(String(character.symbol.character))
                                    .font(.caption.bold().monospaced())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 3)
                                    .background(Self.colour(of: character.symbol))
                                    .fixedSize()
                                    .offset(y: -16)
                            }
                            .position(x: box.midX, y: box.midY)
                    }
                }
                .accessibilityHidden(true)
            }
    }

    private static func colour(of symbol: SevenSegmentCharacter.Symbol) -> Color {
        switch symbol {
        case .digit: .green
        case .dot: .yellow
        case .minus: .pink
        }
    }
}
