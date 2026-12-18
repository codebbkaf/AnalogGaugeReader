import SwiftUI

struct HomeView: View {
    let isCameraAvailable: Bool
    let takePhoto: () -> Void
    let choosePhoto: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "gauge.with.needle")
                    .font(.system(size: 72))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("拍下或選取一張指針式儀表的照片。照片不會離開這支裝置。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)

                VStack(spacing: 12) {
                    Button(action: takePhoto) {
                        Label("拍照", systemImage: "camera").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!isCameraAvailable)

                    if !isCameraAvailable {
                        Text("這部裝置沒有可用的相機，請改從相簿選取照片。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Button(action: choosePhoto) {
                        Label("從相簿選取", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            }
            .frame(maxWidth: 480)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("儀表讀取")
    }
}

#Preview {
    NavigationStack { HomeView(isCameraAvailable: true, takePhoto: {}, choosePhoto: {}) }
}
