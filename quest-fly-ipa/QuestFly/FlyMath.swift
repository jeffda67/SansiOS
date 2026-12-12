import Foundation

/// Headlock free-cam math, ported faithfully from quest_fly.py (the fixed
/// Python version). Pure Swift/Foundation so it can be unit-tested with
/// swiftc on the CI runner before the app build.
struct FlyState {
    var x = 0.0, y = 0.0, z = 0.0, yaw = 0.0, pitch = 0.0
    mutating func reset() { x = 0; y = 0; z = 0; yaw = 0; pitch = 0 }
}

enum FlyMath {
    static let props = ["translation.x", "translation.y", "translation.z",
                        "rotation.x", "rotation.y", "rotation.z"]
    static let lookRateDeg = 120.0
    static let deadzone = 0.15

    private static func clamp1(_ v: Double) -> Double { max(-1, min(1, v)) }

    /// Camera rotation Ry(yaw)*Rx(pitch), no roll -> Euler {x,y,z} degrees (YXZ).
    static func eulerYXZ(yawDeg: Double, pitchDeg: Double) -> [Double] {
        let y = yawDeg * .pi / 180, p = pitchDeg * .pi / 180
        let c = cos(y), s = sin(y), cp = cos(p), sp = sin(p)
        let m13 = s * cp, m23 = -sp, m33 = c * cp
        let m21 = 0.0, m22 = cp, m31 = -s, m11 = c
        let x = asin(-clamp1(m23))
        var yy = 0.0, z = 0.0
        if abs(m23) < 0.9999999 {
            yy = atan2(m13, m33)
            z = atan2(m21, m22)
        } else {
            yy = atan2(-m31, m11)
        }
        let d = 180.0 / .pi
        return [x * d, yy * d, z * d]
    }

    /// mf/mr/mu analog [-1,1] forward/right/up. Forward follows look.
    static func step(_ s: inout FlyState, mf: Double, mr: Double, mu: Double,
                     speed: Double, boost: Bool, dt: Double, pitchFly: Bool = true) {
        let y = s.yaw * .pi / 180
        let p = (pitchFly ? s.pitch : 0) * .pi / 180
        let f = (-sin(y) * cos(p), sin(p), -cos(y) * cos(p))
        let r = (cos(y), 0.0, -sin(y))
        let v = speed * (boost ? 4.0 : 1.0) * dt
        s.x += (f.0 * mf + r.0 * mr) * v
        s.y += (f.1 * mf + mu) * v
        s.z += (f.2 * mf + r.2 * mr) * v
    }

    static func wrapDeg(_ v: Double) -> Double {
        var r = (v + 180).truncatingRemainder(dividingBy: 360)
        if r < 0 { r += 360 }
        return r - 180
    }

    /// Right stick: push right = look right, push up (axis -1) = look up.
    /// No pitch clamp — full range, straight up, over the top, any direction.
    static func applyLook(_ s: inout FlyState, lookX: Double, lookY: Double, dt: Double) {
        s.yaw = wrapDeg(s.yaw - lookX * lookRateDeg * dt)
        s.pitch = wrapDeg(s.pitch - lookY * lookRateDeg * dt)
    }

    static func currentProps(_ s: FlyState) -> [Double] {
        // Quest/Unity rotation signs are opposite our yaw/pitch state:
        // rotation.x positive looks DOWN, rotation.y positive turns RIGHT.
        // Our state is pitch positive = up, yaw positive = left, so flip both
        // or pushing the stick up makes you look down instead of up.
        let e = eulerYXZ(yawDeg: -s.yaw, pitchDeg: -s.pitch)
        return [s.x, s.y, s.z, e[0], e[1], e[2]]
    }

    static func fmt(_ v: Double) -> String {
        let v = abs(v) < 5e-4 ? 0.0 : v
        return String(format: "%.3f", v)
    }

    /// Radial deadzone with rescaling; magnitude clamped to 1.
    static func applyDeadzone(x: Double, y: Double, dz: Double = deadzone) -> (Double, Double) {
        let m = hypot(x, y)
        if m < dz { return (0, 0) }
        let scaled = min(1.0, (m - dz) / (1.0 - dz))
        return (x / m * scaled, y / m * scaled)
    }

    static func combine(_ a: Double, _ b: Double) -> Double {
        abs(b) > abs(a) ? b : a
    }
}
