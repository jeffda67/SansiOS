import SwiftUI
import GameController

@MainActor
final class FlyModel: ObservableObject {
    @Published var status = "Not connected"
    @Published var connected = false
    @Published var flying = false
    @Published var controllerName: String?
    @Published var valuesText = "x 0.00  y 0.00  z 0.00   yaw 0  pitch 0"
    @Published var speed = 2.0

    private let adb = AdbClient()
    private var state = FlyState()
    private var sent: [String: String] = [:]
    private var lastTick = Date()
    private var lastSend = Date.distantPast
    private var timer: Timer?

    // Touch input
    var touchMf = 0.0, touchMr = 0.0, touchMu = 0.0, touchBoost = false
    private var boostToggle = false
    private var prevPadButtons: Set<String> = []

    init() {
        adb.onStatus = { [weak self] text in
            Task { @MainActor in self?.status = text }
        }
        adb.onDisconnect = { [weak self] text in
            Task { @MainActor in
                guard let self, self.connected else { return }
                self.connected = false
                self.flying = false
                UIApplication.shared.isIdleTimerDisabled = false
                self.status = text
            }
        }
        NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshController() }
        }
        NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.prevPadButtons = []
                self?.refreshController()
            }
        }
        refreshController()
        timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func refreshController() {
        if let pad = GCController.controllers().first(where: { $0.extendedGamepad != nil }) {
            controllerName = pad.vendorName ?? pad.productCategory
        } else {
            controllerName = nil
        }
    }

    func connect(host: String, portText: String) {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { status = "Enter the Quest IP first."; return }
        guard let port = UInt16(portText.trimmingCharacters(in: .whitespaces)) else {
            status = "Port must be a number (5555)."
            return
        }
        status = "Connecting to \(host):\(port)…"
        Task {
            do {
                try await adb.connect(host: host, port: port)
                connected = true
                status = "Connected. Press A / Fly ON."
            } catch {
                connected = false
                status = error.localizedDescription
            }
        }
    }

    func disconnect() {
        if flying { setFly(false) }
        adb.disconnect()
        connected = false
        status = "Disconnected."
    }

    func setFly(_ on: Bool) {
        if on {
            guard connected else { status = "Connect first."; return }
            flying = true
            sent = [:]
            UIApplication.shared.isIdleTimerDisabled = true
            adb.sendShellLine("setprop debug.oculus.headlock 1")
            status = "FLYING — left stick move, right stick look"
        } else {
            flying = false
            UIApplication.shared.isIdleTimerDisabled = false
            state.reset()
            sent = [:]
            if connected { adb.zeroAll() }
            status = "Fly off, everything zeroed."
        }
    }

    func resetPosition() {
        state.reset()
        sent = [:]
    }

    func dragLook(dx: Double, dy: Double) {
        state.yaw = FlyMath.wrapDeg(state.yaw - dx * 0.25)
        state.pitch = FlyMath.wrapDeg(state.pitch - dy * 0.25)
    }

    private func tick() {
        let now = Date()
        let dt = min(now.timeIntervalSince(lastTick), 0.1)
        lastTick = now

        var mf = touchMf, mr = touchMr, mu = touchMu
        var lookX = 0.0, lookY = 0.0
        var boost = touchBoost || boostToggle

        if let pad = GCController.controllers().first(where: { $0.extendedGamepad != nil })?.extendedGamepad {
            // GameController axes: y up = +1. Convert to the Python
            // convention (stick up = -1) that FlyMath.applyLook expects.
            let (lx, ly) = FlyMath.applyDeadzone(
                x: Double(pad.leftThumbstick.xAxis.value),
                y: Double(pad.leftThumbstick.yAxis.value))
            let (rx, ry) = FlyMath.applyDeadzone(
                x: Double(pad.rightThumbstick.xAxis.value),
                y: Double(pad.rightThumbstick.yAxis.value))
            mf = FlyMath.combine(mf, ly)
            mr = FlyMath.combine(mr, lx)
            lookX = rx
            lookY = -ry
            let padMu = Double(pad.rightTrigger.value) - Double(pad.leftTrigger.value)
                + (pad.rightShoulder.isPressed ? 1 : 0)
                - (pad.leftShoulder.isPressed ? 1 : 0)
                + Double(pad.dpad.yAxis.value)
            mu = FlyMath.combine(mu, max(-1, min(1, padMu)))
            if pad.dpad.xAxis.value != 0 { mr = Double(pad.dpad.xAxis.value) }
            if pad.buttonX.isPressed { boost = true }

            var held: Set<String> = []
            if pad.buttonA.isPressed { held.insert("a") }
            if pad.buttonB.isPressed { held.insert("b") }
            if pad.buttonY.isPressed { held.insert("y") }
            if pad.buttonMenu.isPressed { held.insert("menu") }
            if pad.rightThumbstickButton?.isPressed == true { held.insert("r3") }
            if pad.leftThumbstickButton?.isPressed == true { held.insert("l3") }
            let pressed = held.subtracting(prevPadButtons)
            prevPadButtons = held
            if pressed.contains("a") || pressed.contains("menu") { setFly(!flying) }
            if pressed.contains("b") || pressed.contains("r3") { resetPosition() }
            if pressed.contains("y") || pressed.contains("l3") { boostToggle.toggle() }
        } else if !prevPadButtons.isEmpty {
            prevPadButtons = []
        }

        guard flying else { return }
        if lookX != 0 || lookY != 0 {
            FlyMath.applyLook(&state, lookX: lookX, lookY: lookY, dt: dt)
        }
        FlyMath.step(&state, mf: mf, mr: mr, mu: mu, speed: speed, boost: boost, dt: dt)

        if now.timeIntervalSince(lastSend) >= 0.04 {
            let props = FlyMath.currentProps(state)
            var parts: [String] = []
            for (name, val) in zip(FlyMath.props, props) {
                let s = FlyMath.fmt(val)
                if sent[name] != s {
                    sent[name] = s
                    parts.append("setprop debug.oculus.headlock.\(name) \(s)")
                }
            }
            if !parts.isEmpty {
                adb.sendShellLine(parts.joined(separator: "; "))
                lastSend = now
            }
            valuesText = String(
                format: "x %.2f  y %.2f  z %.2f   yaw %.0f  pitch %.0f%@",
                state.x, state.y, state.z, state.yaw, state.pitch,
                boost ? "  BOOST" : "")
        }
    }
}

struct ContentView: View {
    @StateObject private var model = FlyModel()
    @AppStorage("questIp") private var questIp = ""
    @AppStorage("questPort") private var questPort = "5555"

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Quest Fly").font(.title2).bold()
                Text(model.status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(model.controllerName.map { "🎮 \($0)" }
                     ?? "🎮 No controller — pair in iOS Settings > Bluetooth, or use touch")
                    .font(.subheadline)

                HStack {
                    TextField("Quest IP", text: $questIp)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    TextField("Port", text: $questPort)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                }
                HStack {
                    Button(model.connected ? "Disconnect" : "Connect") {
                        if model.connected {
                            model.disconnect()
                        } else {
                            model.connect(host: questIp, portText: questPort)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    Button(model.flying ? "Fly OFF" : "Fly ON") {
                        model.setFly(!model.flying)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.connected)
                    Button("Reset") { model.resetPosition() }
                        .buttonStyle(.bordered)
                }
                Text("Classic ADB WiFi on port 5555 must be enabled on the Quest first. "
                     + "With root: setprop service.adb.tcp.port 5555; stop adbd; start adbd "
                     + "— or enable it once from another device. First connect: tap Allow in the headset.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(alignment: .top, spacing: 10) {
                    JoystickView { mf, mr in
                        model.touchMf = mf
                        model.touchMr = mr
                    }
                    VStack(spacing: 8) {
                        HoldButton(title: "▲ Up") { model.touchMu = $0 ? 1 : 0 }
                        HoldButton(title: "▼ Down") { model.touchMu = $0 ? -1 : 0 }
                        HoldButton(title: "⚡ Boost") { model.touchBoost = $0 }
                    }
                    .frame(width: 86)
                    LookPadView { dx, dy in model.dragLook(dx: dx, dy: dy) }
                }
                .frame(height: 190)

                HStack {
                    Text("Speed")
                    Slider(value: $model.speed, in: 0.5...6, step: 0.1)
                    Text(String(format: "%.1f", model.speed))
                        .monospacedDigit()
                }
                Text(model.valuesText).font(.system(.footnote, design: .monospaced))
                Text("Controller: left stick move · right stick look any direction · "
                     + "RT/LT up/down · A Fly · B reset · X boost · Y boost toggle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
    }
}

struct JoystickView: View {
    var onChange: (Double, Double) -> Void // mf, mr
    @State private var knob = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = min(geo.size.width, geo.size.height) / 2 - 34
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .foregroundStyle(.secondary)
                Circle()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: 62, height: 62)
                    .offset(knob)
                VStack {
                    Spacer()
                    Text("MOVE").font(.caption).foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        var dx = value.location.x - center.x
                        var dy = value.location.y - center.y
                        let m = hypot(dx, dy)
                        if m > radius { dx *= radius / m; dy *= radius / m }
                        knob = CGSize(width: dx, height: dy)
                        let (ax, ay) = FlyMath.applyDeadzone(
                            x: dx / radius, y: dy / radius)
                        onChange(-ay, ax)
                    }
                    .onEnded { _ in
                        knob = .zero
                        onChange(0, 0)
                    }
            )
        }
        .frame(width: 140)
    }
}

struct LookPadView: View {
    var onDrag: (Double, Double) -> Void
    @State private var last: CGPoint?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                .foregroundStyle(.secondary)
            Text("Drag to\nlook around")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if let last {
                        onDrag(Double(value.location.x - last.x),
                               Double(value.location.y - last.y))
                    }
                    last = value.location
                }
                .onEnded { _ in last = nil }
        )
    }
}

struct HoldButton: View {
    let title: String
    var onHold: (Bool) -> Void
    @State private var held = false

    var body: some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(held ? Color.accentColor : Color.secondary.opacity(0.2))
            .foregroundStyle(held ? Color.white : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !held { held = true; onHold(true) }
                    }
                    .onEnded { _ in
                        held = false
                        onHold(false)
                    }
            )
    }
}
