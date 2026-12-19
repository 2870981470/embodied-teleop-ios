import Foundation
import simd

let filter = MotionFilter()
let origin = QuatMath.identity
for i in 0...50 {
    let q = i % 2 == 0 ? origin : origin.map { -$0 }
    let result = filter.update(q, time: Double(i) / 100, speed: 0, acceleration: 0)
    precondition(result == origin)
}
precondition(filter.locked)
precondition(filter.update(origin, time: 0.4, speed: 0, acceleration: 0) == nil)
precondition(filter.update([0,0,0,0], time: 0.51, speed: 0, acceleration: 0) == nil)
let turn = QuatMath.exp([0,0,1])
_ = filter.update(turn, time: 0.52, speed: 1, acceleration: 0)
precondition(!filter.locked)
let dt = 1.0 / 30
for lock in [0, 4] {
    var trajectory = AttitudeTrajectory(origin)
    var last = 0.0
    for i in 0..<180 {
        let before = trajectory.output
        trajectory.advance(phone: i < 20 ? QuatMath.conj(turn) : turn,
                           reference: origin, base: origin, gain: 1, locks: lock, elapsed: dt)
        let speed = rotationError(trajectory.output, before)[2] / dt
        precondition(abs(speed) <= 1.20001 && abs(speed - last) <= 6 * dt + 0.00001)
        precondition(abs(QuatMath.norm(trajectory.output) - 1) < 1e-9)
        last = speed
    }
    precondition(QuatMath.norm(rotationError(trajectory.output, lock == 0 ? turn : origin)) < 1e-5)
}
print("Motion checks passed")

if CommandLine.arguments.count > 1 {
    let csv = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    let replay = MotionFilter()
    var peak = 0.0
    var count = 0
    for line in csv.split(separator: "\n").dropFirst() {
        let v = line.split(separator: ",").compactMap { Double($0) }
        guard v.count == 16, let q = replay.update(Array(v[1...4]), time: v[0],
            speed: v[5], acceleration: v[6]) else { fatalError("Invalid frame") }
        if count >= 100 { peak = max(peak, QuatMath.norm(rotationError(q, Array(v[7...10])))) }
        count += 1
    }
    print("Frames", count, "peak replay error after warmup (deg)", peak * 180 / Double.pi)
}

let camera = CameraPose(time: 0, position: .zero, forward: SIMD3(0, 0, -1))
let axes: [SIMD3<Double>] = [SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0)]
for (axis, direction) in axes.enumerated() {
    var controller = SpatialControl(camera, robot: .zero, speedLimit: 0.08)!
    let pose = CameraPose(time: 1, position: direction * 0.10, forward: camera.forward)
    var actual = SIMD3<Double>.zero
    var previous = 0.0
    for _ in 0..<150 {
        let cmd = controller.command(pose, actual: actual, gain: 0.5, elapsed: dt)!
        let speed = cmd[axis] * 0.08
        precondition(abs(speed - previous) <= 0.35 * dt + 1e-8)
        precondition(QuatMath.norm(cmd) <= 0.750001)
        for j in 0..<3 where j != axis { precondition(abs(cmd[j]) < 1e-8) }
        actual[axis] += speed * dt
        previous = speed
    }
    precondition(abs(actual[axis] - 0.05) < 0.0021)
    controller.hold()
    precondition(controller.command(pose, actual: SIMD3(repeating: 1), gain: 1, elapsed: dt) == nil)
}
let vertical = CameraPose(time: 0, position: .zero, forward: SIMD3(0, 1, 0))
precondition(SpatialControl(vertical, robot: .zero, speedLimit: 0.08) == nil)
// Test non-default headings, every axis mask and sub-threshold jitter.
for heading in [0.0, Double.pi / 2, -Double.pi / 2, Double.pi] {
    let forward = SIMD3(sin(heading), 0.0, -cos(heading))
    let left = SIMD3(forward.z, 0.0, -forward.x)
    let start = CameraPose(time: 0, position: .zero, forward: forward)
    let move = (forward + left + SIMD3(0.0, 1.0, 0.0)) * 0.02
    let pose = CameraPose(time: 0.1, position: move, forward: forward)
    for mask in 0...7 {
        var ctrl = SpatialControl(start, robot: .zero, speedLimit: 0.08)!
        let command = ctrl.command(pose, actual: .zero, gain: 1, elapsed: dt, locks: mask)!
        for i in 0..<3 {
            if mask & (1 << i) == 0 { precondition(command[i] > 0) }
            else { precondition(command[i] == 0) }
        }
    }
}
var quietControl = SpatialControl(camera, robot: .zero, speedLimit: 0.08)!
for i in 0..<100 {
    let jitter = SIMD3(i % 2 == 0 ? 0.002 : -0.002, 0.0, 0.0)
    let cmd = quietControl.command(camera, actual: jitter, gain: 1, elapsed: dt)
    precondition(cmd == [0.0, 0.0, 0.0])
}
print("Spatial checks passed")

// Manual sticks: common radial response, independent axes, bounded combined output.
precondition(TeleopMath.left(dx: .nan, dyUp: 0).magnitude == 0)
precondition(TeleopMath.shapeLinear(.infinity) == 0)
precondition(TeleopMath.attitude(dx: 0.08, dyUp: 0.08) == [0, 0, 0])
precondition(TeleopMath.attitude(dx: 0.04, dyUp: 0.8)[2] == 0)
precondition(TeleopMath.attitude(dx: -1, dyUp: 0) == [0, 0, -1])
precondition(TeleopMath.attitude(dx: 0, dyUp: 1) == [0, 1, 0])
for degree in 0..<360 {
    let angle = Double(degree) * Double.pi / 180
    for radius in [0.0, 0.1, 0.12, 0.13, 0.5, 0.8, 1.0] {
        let dx = sin(angle) * radius
        let dy = cos(angle) * radius
        let pad = TeleopMath.left(dx: dx, dyUp: dy)
        let angles = TeleopMath.attitude(dx: dx, dyUp: dy)
        let expected = max(0, (radius - 0.12) / 0.88)
        precondition(abs(QuatMath.norm(angles) - expected) < 1e-10)
        for auxiliary in [-1.0, 0, 0.5, 1] {
            let lin = TeleopMath.combine(left: pad, rightSigned: TeleopMath.shapeLinear(auxiliary))
            let ang = TeleopMath.attitudeWithRoll(pitchYaw: angles, rollRaw: auxiliary)
            for vector in [lin.vLinNorm, ang] {
                let fine = TeleopMath.manualOutput(vector, gear: .fine)
                precondition(TeleopMath.manualOutput(vector, gear: .standard) == vector)
                let fast = TeleopMath.manualOutput(vector, gear: .fast)
                precondition(QuatMath.norm(fast) <= 1.00000001)
                precondition(QuatMath.norm(fast) + 1e-10 >= QuatMath.norm(vector))
                precondition(QuatMath.norm(QuatMath.cross(fast, vector)) < 1e-10)
                precondition(QuatMath.norm(fine) <= 0.35000001)
                precondition(QuatMath.norm(QuatMath.cross(fine, vector)) < 1e-10)
            }
        }
    }
}
print("Joystick checks passed")

var detents = StickDetents()
precondition(detents.update(x: 0) == .contact)
precondition(detents.update(x: 0.13) == .travel)
for _ in 0..<100 {
    precondition(detents.update(x: 0.115) == nil)
    precondition(detents.update(x: 0.125) == nil)
}
precondition(detents.update(x: 1) == .edge)
precondition(detents.update(x: 0.96) == nil)
precondition(detents.update(x: 1) == nil)
precondition(detents.update(x: 0.05) == .center)
precondition(detents.end() == nil)
precondition(detents.update(x: 0.4, y: 0.4) == .contact)
precondition(detents.update(x: 0.02, y: 0.4) == .axis)
precondition(detents.update(x: 0.04, y: 0.4) == nil)
precondition(detents.update(x: 0.02, y: 0.4) == nil)
precondition(detents.end() == .center)
precondition(detents.end() == nil)
print("Haptic event checks passed")

// 40 mm/s out, pause, reverse, stop. Include a one-tick feedback lag.
for fast in [false, true] {
for direction in axes {
    var follow = SpatialControl(camera, robot: .zero, speedLimit: 0.08, fast: fast)!
    var actual = SIMD3<Double>.zero
    var measured = actual
    var sum = 0.0
    for i in 0..<240 {
        let t = Double(i) / 30
        let position = direction * (0.04 * max(0, min(t, 2, 5 - t)))
        let frame = CameraPose(time: t, position: position, forward: camera.forward)
        let cmd = follow.command(frame, actual: measured, gain: 1, elapsed: dt)!
        measured = actual
        actual += SIMD3(cmd[0], cmd[1], cmd[2]) * (0.08 * dt)
        let e = position - actual
        if i < 150 { sum += sqrt(e.x * e.x + e.y * e.y + e.z * e.z) }
    }
    precondition(sum / 150 < 0.004)
    precondition(abs(actual.x) + abs(actual.y) + abs(actual.z) < 0.002)
}
}
print("Spatial reversal checks passed")

var calibration = CalibrationWindow()
calibration.push(origin, time: 1, speed: 0.6, acceleration: 0.1)
precondition(!calibration.ready)
for i in 1...20 {
    let sample = i % 2 == 0 ? origin : origin.map { -$0 }
    calibration.push(sample, time: 1 + Double(i) / 100, speed: 0.03, acceleration: 0.01)
    if i < 16 { precondition(!calibration.ready) }
}
precondition(calibration.ready)
precondition(QuatMath.norm(rotationError(calibration.mean!, origin)) < 1e-7)
calibration.push(turn, time: 1.21, speed: 0, acceleration: 0)
precondition(!calibration.ready)
calibration.push(turn, time: 1.5, speed: 0, acceleration: 0)
precondition(!calibration.ready)
print("Calibration checks passed")

// Synthetic pivot, with different calibration and test motions.
func checkWristPivot() throws {
    let lever = SIMD3(0.08, -0.03, 0.14)
    let center = SIMD3(0.33, 0.10, -0.25)
    func pose(_ i: Int, _ axis: SIMD3<Double>, _ angle: Double,
              _ translation: SIMD3<Double> = .zero) -> CameraPose {
        let r = simd_double3x3(simd_quatd(angle: angle, axis: axis))
        return CameraPose(time: Double(i) / 30, position: center + translation - r * lever,
                          forward: -r.columns.2, rotation: r)
    }
    let x = SIMD3(1.0, 0.0, 0.0)
    let y = SIMD3(0.0, 1.0, 0.0)
    let frames = (0..<180).map { i in
        pose(i, i < 90 ? y : x, 0.44 * sin(Double(i) * Double.pi / 45))
    }
    let fit = try WristPivot.fit(frames)
    precondition(simd_distance(fit.lever, lever) < 1e-8)
    precondition((try? WristPivot.fit(Array(frames.prefix(90)))) == nil)
    var bad = frames
    bad[40] = pose(40, y, 0, SIMD3(0.05, 0, 0))
    precondition((try? WristPivot.fit(bad)) == nil)
    let start = pose(0, x, 0)
    var ctrl = SpatialControl(start, robot: .zero, speedLimit: 0.08, pivot: fit)!
    for i in 1...90 {
        let sample = pose(i, simd_normalize(x + y), 0.6 * sin(Double(i) / 15))
        let cmd = ctrl.command(sample, actual: .zero, gain: 1, elapsed: 1.0 / 30)
        precondition(cmd == [0.0, 0.0, 0.0])
        precondition(simd_length(ctrl.input) < 1e-8)
    }
    for angle in [0.0, 0.4] {
        let moved = pose(91, y, angle, SIMD3(-0.01, 0.02, -0.03))
        var mixed = SpatialControl(start, robot: .zero, speedLimit: 0.08, pivot: fit)!
        let cmd = mixed.command(moved, actual: .zero, gain: 1, elapsed: 1.0 / 30)!
        precondition(simd_distance(mixed.input, SIMD3(0.03, 0.01, 0.02)) < 1e-8)
        precondition(cmd.allSatisfy { $0 > 0 })
        var direct = SpatialControl(start, robot: .zero, speedLimit: 0.08, pivot: fit)!
        let v = direct.command(moved, actual: .zero, gain: 1, elapsed: 1.0 / 30, generatePose: true)!
        for i in 0..<3 {
            precondition(abs(direct.positionGoal[i] - v[i] * 0.08 / 30) < 1e-9)
        }
    }
}
try checkWristPivot()
print("Wrist pivot checks passed")


func checkDirectActions() {
    let cfg: [String: Any] = ["vel_frame": "base", "v_max": 0.08, "w_max": 1.2,
                              "accel_lin": 0.6, "accel_ang": 3.0]
    let limits = ActionLimits(config: cfg)!
    let p = [0.3, 0.1, 0.4]
    let q = QuatMath.exp([0.3, 0, 0])
    let actual = EndEffectorPose(position: p, quaternion: q)
    let zero = [0.0, 0.0, 0.0]
    var engine = ActionEngine(limits: limits)
    let turn = [0.0, 0.0, 1.0]
    for i in 0...5 {
        let measured = i == 0 ? actual : EndEffectorPose(position: [0.301, 0.1, 0.4], quaternion: q)
        let packet = engine.generate(mode: .pose, time: Double(i) / 30, actual: measured,
            linear: zero, angular: turn, orientation: nil, position: nil, gripper: 0.5, lockXYZ: true)!
        precondition((packet["position"] as? [Double]) == p)
        if i > 0 { precondition(rotationError(packet["quaternion"] as! [Double], q)[2] > 0) }
    }
    engine.reset()
    let goal = QuatMath.mul(QuatMath.exp([0, 0, 0.2]), q)
    let delta = engine.generate(mode: .delta, time: 1, actual: actual, linear: zero, angular: zero,
        orientation: goal, position: [0.31, 0.1, 0.4], gripper: 0.7, lockXYZ: false)!
    precondition((delta["reference"] as? [Double]) == p + q)
    let a = delta["action"] as! [Double]
    precondition(a.count == 7 && abs(a[0] - 0.01) < 1e-9 && abs(a[5] - 0.2) < 1e-9 && a[6] == 0.7)
    engine.reset()
    for t in [0.0, 0.03, 0.3] {
        let packet = engine.generate(mode: .twist, time: t, actual: actual, linear: [1, 0, 0],
            angular: zero, orientation: nil, position: nil, gripper: 0, lockXYZ: false)
        if t == 0.3 { precondition(packet == nil); continue }
        let v = packet!["linear"] as! [Double]
        precondition(abs(v[0] - 0.6 * t) < 1e-9)
    }
}
checkDirectActions()
print("Direct action checks passed")
