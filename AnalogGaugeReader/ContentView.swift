//
//  ContentView.swift
//  AnalogGaugeReader
//
//  Created by red on 2026/12/17.
//

import GaugeCore
import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var photo: GaugePhoto?
    @State private var sevenSegmentPhoto: GaugePhoto?
    /// What the next picked or taken photo is for.
    @State private var purpose = Purpose.gauge
    /// Kept for the life of the app, so that a new run waits until the old one has stopped.
    @State private var comparison = MethodComparisonModel()
    @State private var isPickerPresented = false
    @State private var isCameraPresented = false
    /// Where 重新選擇 goes back to.
    @State private var isPhotoFromCamera = false
    private let isCameraAvailable = CameraService.isCameraAvailable
    /// Set only while the picked photo is being loaded, so the same one can be picked again.
    @State private var pickedItem: PhotosPickerItem?
    @State private var loadingError: PhotoLoadingError?
    @State private var isLiveMethodChoicePresented = false
    @State private var liveSession: LiveSession?

    var body: some View {
        NavigationStack {
            HomeView(
                isCameraAvailable: isCameraAvailable,
                takePhoto: { purpose = .gauge; openCamera() },
                choosePhoto: { purpose = .gauge; isPickerPresented = true },
                startLiveGauge: { isLiveMethodChoicePresented = true },
                takeSevenSegmentPhoto: { purpose = .sevenSegment; openCamera() },
                chooseSevenSegmentPhoto: { purpose = .sevenSegment; isPickerPresented = true },
                startLiveSevenSegment: {
                    liveSession = LiveSession(recognizer: SevenSegmentModelInfo.liveRecognizer())
                }
            )
            .navigationDestination(item: $photo) { photo in
                PhotoPreviewView(photo: photo, comparison: comparison) {
                    if isPhotoFromCamera { openCamera() } else { isPickerPresented = true }
                }
            }
            .navigationDestination(item: $liveSession) { session in
                LiveRecognitionView(recognizer: session.recognizer)
            }
            .confirmationDialog(
                "選擇即時辨識的做法", isPresented: $isLiveMethodChoicePresented,
                titleVisibility: .visible
            ) {
                ForEach(LiveGaugeMethod.allCases) { method in
                    Button(method.name) { liveSession = LiveSession(recognizer: method.recognizer()) }
                }
            } message: {
                Text("只提供 Core ML 做法；語言模型每張要好幾秒，不適合即時辨識。")
            }
            .navigationDestination(item: $sevenSegmentPhoto) { photo in
                SevenSegmentResultView(photo: photo) {
                    if isPhotoFromCamera { openCamera() } else { isPickerPresented = true }
                }
            }
        }
        .fullScreenCover(isPresented: $isCameraPresented) {
            CameraView { captured in
                show(captured)
                isPhotoFromCamera = true
                isCameraPresented = false
            }
        }
        .overlay {
            if pickedItem != nil {
                ProgressView("正在載入照片…")
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        // Runs outside the app, so it needs no permission for the photo library.
        .photosPicker(
            isPresented: $isPickerPresented, selection: $pickedItem, matching: .images,
            preferredItemEncoding: .current)
        .task(id: pickedItem) { await loadPickedItem() }
        .onChange(of: photo == nil && sevenSegmentPhoto == nil) { _, isHome in
            // Going back to the home screen also abandons a photo that is still loading.
            if isHome { pickedItem = nil }
        }
        .alert(
            "無法載入照片",
            isPresented: Binding(
                get: { loadingError != nil }, set: { if !$0 { loadingError = nil } }),
            presenting: loadingError
        ) { _ in
            Button("好") {}
        } message: { error in
            Text(error.localizedDescription)
        }
    }

    private enum Purpose { case gauge, sevenSegment }

    private func show(_ loaded: GaugePhoto) {
        switch purpose {
        case .gauge: photo = loaded
        case .sevenSegment: sevenSegmentPhoto = loaded
        }
    }

    private func openCamera() {
        // Abandons a photo that is still loading, so it cannot replace the new one.
        pickedItem = nil
        isCameraPresented = true
    }

    /// Picking another photo cancels this task and starts a new one.
    private func loadPickedItem() async {
        guard let pickedItem else { return }
        let result: Result<GaugePhoto, Error>
        do {
            result = .success(try await GaugePhoto.load(from: pickedItem))
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let loaded):
            show(loaded)
            isPhotoFromCamera = false
        case .failure(let error): loadingError = error as? PhotoLoadingError ?? .unavailable
        }
        self.pickedItem = nil
    }
}

#Preview {
    ContentView()
}
