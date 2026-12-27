import SwiftUI
import UIKit

/// iOS does not let an app in the background submit GPU work. MLX's command buffer is then
/// aborted ("Insufficient Permission (to submit GPU work from background)") and the app is
/// killed. So model work runs only in the foreground:
///
/// - When the scene stops being active (home button, app switcher, lock, a call), the work is
///   stopped at once. At `.inactive` the GPU may still be used, so the token being computed can
///   finish; by `.background` it would be too late.
/// - While the work runs the screen does not lock by itself, because the auto-lock is the usual
///   way a long run ends up in the background.
struct ForegroundGPUWork: ViewModifier {
    let isRunning: Bool
    let stop: () -> Void
    @Binding var wasInterrupted: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                guard phase != .active, isRunning else { return }
                stop()
                wasInterrupted = true
            }
            .onChange(of: isRunning, initial: true) { _, running in
                UIApplication.shared.isIdleTimerDisabled = running
                if running { wasInterrupted = false }
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

extension View {
    /// Stops the model work when the app leaves the foreground; see `ForegroundGPUWork`.
    func runsModelsInForegroundOnly(
        isRunning: Bool, wasInterrupted: Binding<Bool>, stop: @escaping () -> Void
    ) -> some View {
        modifier(ForegroundGPUWork(isRunning: isRunning, stop: stop, wasInterrupted: wasInterrupted))
    }
}

/// The note shown after `ForegroundGPUWork` stopped a run.
struct InterruptedNote: View {
    var body: some View {
        Label(
            "App 離開前景，辨識已停止並釋放模型（iOS 不允許背景使用 GPU）。請重新開始。",
            systemImage: "pause.circle"
        )
        .font(.footnote)
        .foregroundStyle(.orange)
    }
}
