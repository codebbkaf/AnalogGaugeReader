import GaugeCore
import SwiftUI

struct PhotoPreviewView: View {
    let photo: GaugePhoto
    let comparison: MethodComparisonModel
    let chooseAnother: () -> Void
    @State private var isAnalyzing = false
    @State private var isChoosingMethods = false
    @AppStorage(MethodSelection.storageKey) private var selection = MethodSelection.all
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Image(photo.image, scale: 1, label: Text("所選的儀表照片"))
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .safeAreaInset(edge: .bottom) {
                // Side by side on a phone in landscape, to leave room for the photo.
                let layout = verticalSizeClass == .compact
                    ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                layout {
                    Button { isChoosingMethods = true } label: {
                        Text("辨識做法：已選 \(selection.methods.count) 種").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button { isAnalyzing = true } label: {
                        Text("開始辨識").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.methods.isEmpty)

                    Button(action: chooseAnother) {
                        Text("重新選擇").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .frame(maxWidth: 480)
                .padding()
            }
            .sheet(isPresented: $isChoosingMethods) { MethodSelectionView() }
            .navigationDestination(isPresented: $isAnalyzing) {
                ComparisonView(photo: photo, methods: selection.methods, model: comparison)
            }
            .navigationTitle("預覽")
            .navigationBarTitleDisplayMode(.inline)
    }
}
