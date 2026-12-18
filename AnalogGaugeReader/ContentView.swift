//
//  ContentView.swift
//  AnalogGaugeReader
//
//  Created by red on 2026/12/17.
//

import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var photo: GaugePhoto?
    @State private var isPickerPresented = false
    /// Set only while the picked photo is being loaded, so the same one can be picked again.
    @State private var pickedItem: PhotosPickerItem?
    @State private var loadingError: PhotoLoadingError?

    var body: some View {
        NavigationStack {
            HomeView { isPickerPresented = true }
                .navigationDestination(item: $photo) { photo in
                    PhotoPreviewView(photo: photo) { isPickerPresented = true }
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
        .onChange(of: photo) {
            // Going back to the home screen also abandons a photo that is still loading.
            if photo == nil { pickedItem = nil }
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
        case .success(let loaded): photo = loaded
        case .failure(let error): loadingError = error as? PhotoLoadingError ?? .unavailable
        }
        self.pickedItem = nil
    }
}

#Preview {
    ContentView()
}
