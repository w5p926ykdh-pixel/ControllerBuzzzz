import SwiftUI
import GameController
import CoreHaptics
import AVFoundation

enum RumblePattern: String, CaseIterable, Identifiable {
    case continuous = "Continuous"
    case pulse = "Pulse"
    case wave = "Wave"
    case heartbeat = "Heartbeat"
    
    var id: String { rawValue }
}

final class ControllerMassagerManager: ObservableObject {
    @Published var controllerName: String = "No Controller Connected"
    @Published var statusMessage: String = "Pair controller in iOS Bluetooth Settings"
    @Published var isConnected: Bool = false
    @Published var isRunning: Bool = false
    @Published var intensity: Float = 0.85
    @Published var speed: Float = 1.0
    @Published var selectedPattern: RumblePattern = .continuous
    
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    
    init() {
        activateAudioSession()
        GCController.shouldMonitorBackgroundEvents = true
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerConnected),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDisconnected),
            name: .GCControllerDidDisconnect,
            object: nil
        )
        
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
        if let existing = GCController.controllers().first {
            setupController(existing)
        }
    }
    
    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            statusMessage = "Audio session warning: \(error.localizedDescription)"
        }
    }
    
    @objc private func controllerConnected(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        setupController(controller)
    }
    
    @objc private func controllerDisconnected(_ notification: Notification) {
        stop()
        DispatchQueue.main.async {
            self.isConnected = false
            self.controllerName = "No Controller Connected"
            self.statusMessage = "Disconnected"
            self.engine = nil
        }
    }
    
    private func setupController(_ controller: GCController) {
        DispatchQueue.main.async {
            self.controllerName = controller.vendorName ?? "Wireless Controller"
            self.isConnected = true
        }
        
        guard let haptics = controller.haptics else {
            DispatchQueue.main.async {
                self.statusMessage = "Error: Controller reports no haptic motors"
            }
            return
        }
        
        // Prefer .handles or .default first; .all often fails silently on Bluetooth controllers
        let locality: GCHapticsLocality
        if haptics.supportedLocalities.contains(.handles) {
            locality = .handles
        } else if haptics.supportedLocalities.contains(.default) {
            locality = .default
        } else {
            locality = .all
        }
        
        engine = haptics.createEngine(withLocality: locality)
        engine?.playsHapticsOnly = true
        
        engine?.stoppedHandler = { [weak self] reason in
            DispatchQueue.main.async {
                self?.isRunning = false
                self?.statusMessage = "Engine stopped (code \(reason.rawValue))"
            }
        }
        engine?.resetHandler = { [weak self] in
            try? self?.engine?.start()
            if self?.isRunning == true { self?.start() }
        }
        
        DispatchQueue.main.async {
            self.statusMessage = "Ready (\(locality.rawValue) motors)"
        }
    }
    
    func toggle() {
        isRunning ? stop() : start()
    }
    
    func start() {
        activateAudioSession()
        guard let engine = engine else {
            statusMessage = "Error: Haptic engine unavailable"
            return
        }
        stopPlayerOnly()
        
        do {
            try engine.start()
            let pattern = try buildPattern(for: selectedPattern, intensity: intensity)
            player = try engine.makeAdvancedPlayer(with: pattern)
            player?.loopEnabled = true
            player?.playbackRate = speed
            try player?.start(atTime: CHHapticTimeImmediate)
            DispatchQueue.main.async {
                self.isRunning = true
                self.statusMessage = "Vibrating (\(self.selectedPattern.rawValue))"
            }
        } catch {
            DispatchQueue.main.async {
                self.statusMessage = "Start failed: \(error.localizedDescription)"
            }
        }
    }
    
    func stop() {
        stopPlayerOnly()
        engine?.stop(completionHandler: nil)
        DispatchQueue.main.async {
            self.isRunning = false
            if self.isConnected {
                self.statusMessage = "Stopped"
            }
        }
    }
    
    private func stopPlayerOnly() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }
    
    func updateLiveParameters() {
        guard isRunning else { return }
        start()
    }
    
    private func buildPattern(for type: RumblePattern, intensity: Float) throws -> CHHapticPattern {
        let level = max(0.05, min(1.0, intensity))
        let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
        let strength = CHHapticEventParameter(parameterID: .hapticIntensity, value: level)
        
        var events: [CHHapticEvent] = []
        
        switch type {
        case .continuous:
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [strength, sharpness],
                relativeTime: 0,
                duration: 2.0
            ))
            
        case .pulse:
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [strength, sharpness],
                relativeTime: 0,
                duration: 0.3
            ))
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 0)],
                relativeTime: 0.3,
                duration: 0.3
            ))
            
        case .wave:
            let steps = 10
            let stepDuration = 0.12
            for i in 0..<(steps * 2) {
                let phase = Float(i < steps ? i : (steps * 2 - i)) / Float(steps)
                let val = max(0.05, level * phase)
                events.append(CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: val),
                        sharpness
                    ],
                    relativeTime: Double(i) * stepDuration,
                    duration: stepDuration
                ))
            }
            
        case .heartbeat:
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [strength, sharpness],
                relativeTime: 0.0,
                duration: 0.15
            ))
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: level * 0.75), sharpness],
                relativeTime: 0.24,
                duration: 0.15
            ))
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 0)],
                relativeTime: 0.39,
                duration: 0.55
            ))
        }
        
        return try CHHapticPattern(events: events, parameters: [])
    }
}

struct ContentView: View {
    @StateObject private var manager = ControllerMassagerManager()
    
    var body: some View {
        NavigationView {
            VStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle()
                            .fill(manager.isConnected ? Color.green : Color.red)
                            .frame(width: 12, height: 12)
                        Text(manager.controllerName)
                            .font(.headline)
                        Spacer()
                    }
                    Text(manager.statusMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
                
                Picker("Pattern", selection: $manager.selectedPattern) {
                    ForEach(RumblePattern.allCases) { pattern in
                        Text(pattern.rawValue).tag(pattern)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: manager.selectedPattern) { _ in
                    manager.updateLiveParameters()
                }
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Intensity: \(Int(manager.intensity * 100))%")
                        .font(.subheadline.bold())
                    Slider(value: $manager.intensity, in: 0.1...1.0, step: 0.05) { editing in
                        if !editing { manager.updateLiveParameters() }
                    }
                }
                
                VStack(alignment: .leading, spacing: 8) {
