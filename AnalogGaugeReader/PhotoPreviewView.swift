import SwiftUI

struct PhotoPreviewView: View {
    let photo: GaugePhoto
    let chooseAnother: () -> Void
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
                    // Analysis arrives with US-014.
                    Button {} label: {
                        Text("開始分析").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(true)

                    Button(action: chooseAnother) {
                        Text("重新選擇").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .frame(maxWidth: 480)
                .padding()
            }
            .navigationTitle("預覽")
            .navigationBarTitleDisplayMode(.inline)
    }
}
