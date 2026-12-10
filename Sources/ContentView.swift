import SwiftUI
import GameController
import CoreHaptics

enum RumblePattern: String, CaseIterable, Identifiable {
    case continuous = "Continuous"
    case pulse = "Pulse"
    case wave = "Wave"
    case heartbeat = "Heartbeat"
    
    var id: String { rawValue }
}

final class ControllerMassagerManager: ObservableObject {
    @Published var controllerName: String = "No Controller Connected"
    @Published var isConnected: Bool = false
    @Published var isRunning: Bool = false
    @Published var intensity: Float = 0.85
    @Published var speed: Float = 1.0
    @Published var selectedPattern: RumblePattern = .continuous
    
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    
    init() {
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
    
    @objc private func controllerConnected(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        setupController(controller)
    }
    
    @objc private func controllerDisconnected(_ notification: Notification) {
        stop()
        DispatchQueue.main.async {
            self.isConnected = false
            self.controllerName = "No Controller Connected"
            self.engine = nil
        }
    }
    
    private func setupController(_ controller: GCController) {
        DispatchQueue.main.async {
            self.controllerName = controller.vendorName ?? "Wireless Controller"
            self.isConnected = true
        }
        
        guard let haptics = controller.haptics else { return }
        let locality: GCHapticsLocality = haptics.supportedLocalities.contains(.all)
            ? .all
            : (haptics.supportedLocalities.contains(.handles) ? .handles : .default)
        
        engine = haptics.createEngine(withLocality: locality)
        engine?.stoppedHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.isRunning = false }
        }
        engine?.resetHandler = { [weak self] in
            try? self?.engine?.start()
            if self?.isRunning == true { self?.start() }
        }
    }
    
    func toggle() {
        isRunning ? stop() : start()
    }
    
    func start() {
        guard let engine = engine else { return }
        stopPlayerOnly()
        
        do {
            try engine.start()
            let pattern = try buildPattern(for: selectedPattern, intensity: intensity)
            player = try engine.makeAdvancedPlayer(with: pattern)
            player?.loopEnabled = true
            player?.playbackRate = speed
            try player?.start(atTime: CHHapticTimeImmediate)
            DispatchQueue.main.async { self.isRunning = true }
        } catch {
            print("Haptics error: \(error.localizedDescription)")
        }
    }
    
    func stop() {
        stopPlayerOnly()
        engine?.stop(completionHandler: nil)
        DispatchQueue.main.async { self.isRunning = false }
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
        let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4)
        let strength = CHHapticEventParameter(parameterID: .hapticIntensity, value: level)
        
        var events: [CHHapticEvent] = []
        
        switch type {
        case .continuous:
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [strength, sharpness],
                relativeTime: 0,
                duration: 1.0
            ))
            
        case .pulse:
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [strength, sharpness],
                relativeTime: 0,
                duration: 0.25
            ))
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 0)],
                relativeTime: 0.25,
                duration: 0.25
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
                duration: 0.14
            ))
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: level * 0.75), sharpness],
                relativeTime: 0.22,
                duration: 0.14
            ))
            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 0)],
                relativeTime: 0.36,
                duration: 0.54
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
                HStack {
                    Circle()
                        .fill(manager.isConnected ? Color.green : Color.red)
                        .frame(width: 12, height: 12)
                    Text(manager.controllerName)
                        .font(.headline)
                    Spacer()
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
                    Text("Speed: \(String(format: "%.1fx", manager.speed))")
                        .font(.subheadline.bold())
                    Slider(value: $manager.speed, in: 0.5...2.5, step: 0.1) { editing in
                        if !editing { manager.updateLiveParameters() }
                    }
                }
                
                Spacer()
                
                Button(action: { manager.toggle() }) {
                    Text(manager.isRunning ? "STOP" : "START")
                        .font(.title2.bold())
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .background(manager.isConnected ? (manager.isRunning ? Color.red : Color.blue) : Color.gray)
                        .cornerRadius(16)
                }
                .disabled(!manager.isConnected)
            }
            .padding()
            .navigationTitle("Controller Massager")
        }
    }
}
