import SwiftUI

/// The chosen methods, in a form that `@AppStorage` can keep.
struct MethodSelection: RawRepresentable, Equatable {
    static let storageKey = "readingMethods"
    static let all = MethodSelection(ReadingMethod.allCases)

    private var chosen: Set<ReadingMethod>

    init(_ methods: [ReadingMethod]) { chosen = Set(methods) }

    init(rawValue: String) {
        chosen = Set(rawValue.split(separator: ",").compactMap { ReadingMethod(rawValue: String($0)) })
    }

    var rawValue: String { methods.map(\.rawValue).joined(separator: ",") }

    /// In the order in which they run.
    var methods: [ReadingMethod] { ReadingMethod.allCases.filter(chosen.contains) }

    subscript(method: ReadingMethod) -> Bool {
        get { chosen.contains(method) }
        set { if newValue { chosen.insert(method) } else { chosen.remove(method) } }
    }
}

struct MethodSelectionView: View {
    @AppStorage(MethodSelection.storageKey) private var selection = MethodSelection.all
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(ReadingMethod.allCases) { method in
                        Toggle(isOn: $selection[method]) {
                            Text(method.name)
                            Text("\(method.detail)\n\(method.resources)")
                        }
                    }
                } footer: {
                    Text("辨識時會由上到下依序執行。一次只載入一個模型，以節省記憶體。")
                }
            }
            .navigationTitle("辨識做法")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

#Preview {
    MethodSelectionView()
}
