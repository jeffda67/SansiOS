import Foundation

func check(_ cond: Bool, _ name: String) {
    if !cond {
        print("FAIL: \(name)")
        exit(1)
    }
}

var s = FlyState()
check(FlyMath.eulerYXZ(yawDeg: 0, pitchDeg: 0) == [0, 0, 0], "euler identity")
check(abs(FlyMath.eulerYXZ(yawDeg: 90, pitchDeg: 0)[1] - 90) < 1e-6, "euler yaw")

FlyMath.step(&s, mf: 1, mr: 0, mu: 0, speed: 2, boost: false, dt: 1)
check(abs(s.z + 2) < 1e-9 && abs(s.x) < 1e-9, "forward is -Z")

s.reset(); s.yaw = 90
FlyMath.step(&s, mf: 1, mr: 0, mu: 0, speed: 2, boost: false, dt: 1)
check(abs(s.x + 2) < 1e-9, "facing left, forward is -X")

s.reset(); s.pitch = 90
FlyMath.step(&s, mf: 1, mr: 0, mu: 0, speed: 2, boost: false, dt: 1)
check(abs(s.y - 2) < 1e-6, "looking up, forward climbs")

check(FlyMath.applyDeadzone(x: 0.05, y: 0) == (0, 0), "deadzone center")
let diag = FlyMath.applyDeadzone(x: 1, y: 1)
check(abs(hypot(diag.0, diag.1) - 1) < 1e-9, "diagonal clamped")
check(abs(FlyMath.applyDeadzone(x: 0.575, y: 0).0 - 0.5) < 1e-9, "deadzone rescale")

// Right stick up (axis -1) must look UP, and rotation.x sent to the Quest
// must be negative for up (Unity: rotation.x positive = down).
s.reset(); FlyMath.applyLook(&s, lookX: 0, lookY: -1, dt: 0.5)
check(abs(s.pitch - 60) < 1e-9, "stick up looks up")
check(abs(FlyMath.currentProps(s)[3] + 60) < 1e-6, "rotation.x negative for up")

// Right stick right must look right: yaw state negative (left+),
// rotation.y sent positive (Unity: rotation.y positive = right).
s.reset(); FlyMath.applyLook(&s, lookX: 1, lookY: 0, dt: 0.5)
check(abs(s.yaw + 60) < 1e-9, "stick right looks right")
check(abs(FlyMath.currentProps(s)[4] - 60) < 1e-6, "rotation.y positive for right")

// Any direction: no pitch clamp, straight up and over the top wrap.
s.reset(); FlyMath.applyLook(&s, lookX: 0, lookY: -1, dt: 1.5)
check(abs(abs(s.pitch) - 180) < 1e-9, "pitch to 180")
s.reset(); s.pitch = 170; FlyMath.applyLook(&s, lookX: 0, lookY: -1, dt: 0.25)
check(abs(s.pitch + 160) < 1e-9, "pitch wraps past top")

s.reset(); FlyMath.applyLook(&s, lookX: 0.5, lookY: -0.5, dt: 1)
check(abs(s.yaw + 60) < 1e-9 && abs(s.pitch - 60) < 1e-9, "diagonal look")

check(FlyMath.fmt(-0.0001) == "0.000" && FlyMath.fmt(1.25) == "1.250", "fmt")
print("FlyMath tests: all pass")
