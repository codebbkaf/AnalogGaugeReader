//
//  AnalogGaugeReaderApp.swift
//  AnalogGaugeReader
//
//  Created by red on 2026/12/17.
//

import GaugeCore
import SwiftUI

@main
struct AnalogGaugeReaderApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task(priority: .utility) { await TextFinder.warmUp() }
        }
    }
}
