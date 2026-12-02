import SwiftUI

/// SansiOS guest picker — the UTM-style VM setup screen, over the Inferno engine.
///
/// One device to start (iPhone 11, the only emulated model Inferno boots), one
/// iOS version per attempt, a jailbreak toggle that only ever touches the
/// *guest*, and the JIT status that decides whether the machine may start at
/// all. The app never starts a VM without JIT: without it the translator wedges
/// on the first translated instruction and looks like a hang.
///
/// Choices persist in @AppStorage under `sansios.*` keys. Nothing here talks
/// to the emulator directly — the existing VMModel / Settings own the machine;
/// this view only records what to build and shows whether JIT is ready.
struct SansiOSGuestPicker: View {
    @AppStorage("sansios.device") private var device = GuestDevice.iPhone11.rawValue
    @AppStorage("sansios.iosVersion") private var iosVersion = GuestIOSVersion.v16.rawValue
    @AppStorage("sansios.jailbreak") private var jailbreak = true
    @AppStorage("sansios.guestRAMGB") private var guestRAMGB = 2
    @AppStorage("sansios.jitMode") private var jitMode = JITMode.builtIn.rawValue

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    Picker("Model", selection: $device) {
                        ForEach(GuestDevice.allCases, id: \.self) { d in
                            Text(d.displayName).tag(d.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                    Text("iPhone 11 (T8030 / A13) is the only model Inferno boots. iPhone 8 / SE panels exist in the engine but are not wired to a guest image here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Guest iOS") {
                    Picker("Version", selection: $iosVersion) {
                        ForEach(GuestIOSVersion.allCases, id: \.self) { v in
                            Label(v.displayName, systemImage: v.statusIcon).tag(v.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                    Text(selectedVersion.note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Jailbreak — guest only") {
                    Toggle("Jailbreak the guest", isOn: $jailbreak)
                    Text("Applies the jailbreak bootstrap inside the emulated iPhone only. The real phone is never modified, never jailbroken.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Memory") {
                    Picker("Guest RAM", selection: $guestRAMGB) {
                        Text("1 GB").tag(1)
                        Text("2 GB").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Text("iOS kills any process over 3 GiB, so the guest gets 2 GB and the rest is the app's own. 1 GB is there for a tight phone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("JIT — CPU first") {
                    Picker("JIT mode", selection: $jitMode) {
                        ForEach(JITMode.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(selectedJITMode.note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("JIT status")
                        Spacer()
                        Text(jitStatusText)
                            .foregroundStyle(jitIsReady ? .green : .orange)
                    }
                    if !jitIsReady {
                        Text("Do not start the machine until this reads ready. Without JIT the emulator wedges on the first translated instruction.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Guest image") {
                    Text("The guest image is not bundled — it is built on a computer from Apple's IPSW by ChefKiss's guide, then copied into Files → On My iPhone → SansiOS. See SETUP.md in the repo.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Graphics") {
                    Text("Software framebuffer only in v1 — no GPU acceleration exists for an Inferno guest on an iOS host (see GPU_INVESTIGATION.md). The guest draws at 828×1792.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Guest")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var selectedVersion: GuestIOSVersion {
        GuestIOSVersion(rawValue: iosVersion) ?? .v16
    }

    private var selectedJITMode: JITMode {
        JITMode(rawValue: jitMode) ?? .builtIn
    }

    private var jitIsReady: Bool { JIT.status.isAvailable }

    private var jitStatusText: String {
        switch JIT.status {
        case .available(let via): return "Ready — \(via)"
        case .unavailable(let reason): return "Not ready — \(reason)"
        }
    }
}

enum GuestDevice: String, CaseIterable {
    case iPhone11 = "iPhone12,1"
    var displayName: String { "iPhone 11" }
}

/// iOS 14 is the only proven guest. 16 is the first attempt after it; 17 and
/// 18.5 are experimental and unproven end to end. See GUEST_MATRIX.md.
enum GuestIOSVersion: String, CaseIterable {
    case v14 = "14.0b5"
    case v16 = "16.0"
    case v17 = "17.0"
    case v18 = "18.5"

    var displayName: String {
        switch self {
        case .v14: return "iOS 14.0 beta 5 — proven"
        case .v16: return "iOS 16.0 — first attempt"
        case .v17: return "iOS 17.0 — experimental"
        case .v18: return "iOS 18.5 — experimental"
        }
    }

    var statusIcon: String {
        switch self {
        case .v14: return "checkmark.circle.fill"
        case .v16: return "arrow.up.circle.fill"
        case .v17, .v18: return "exclamationmark.triangle.fill"
        }
    }

    var note: String {
        switch self {
        case .v14:
            return "The only guest tested end to end (18A5351d). Use this if 16 does not boot."
        case .v16:
            return "First attempt after 14. The restore ramdisk was seen hanging in a dyld getfsstat loop on 16.6.1 — unproven until a real boot. Jailbreak bootstrap exists (palera1n rootful 1900)."
        case .v17:
            return "Experimental. iOS 17+ hits the SPRR bug in Inferno (#216, open). No end-to-end boot proven."
        case .v18:
            return "Experimental. 18.0 does not restore at all; 18.5 reportedly boots with many issues and memory corruption. Stretch only."
        }
    }
}

/// Preferred first, fallback second. Built-in is preferred but unverified —
/// it needs the StikJIT helper extension, which this swiftc build does not
/// produce yet (see JIT_PLAN.md). StikDebug is the working fallback today.
enum JITMode: String, CaseIterable {
    case builtIn = "builtin"
    case stikDebug = "stikdebug"

    var displayName: String {
        switch self {
        case .builtIn: return "Built-in"
        case .stikDebug: return "StikDebug"
        }
    }

    var note: String {
        switch self {
        case .builtIn:
            return "Preferred: in-app pairing on iOS 27, TXM JIT on iOS 26+. Not yet in this build — the helper extension is a v2 build change. If it is not ready, use StikDebug below."
        case .stikDebug:
            return "Fallback that works today: launch SansiOS through StikDebug (assign legacy.js, or universal.js on TXM) with LocalDevVPN on and a pairing file imported."
        }
    }
}
