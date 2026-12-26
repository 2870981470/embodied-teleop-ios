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
precondition(TeleopMath.attitude(dx: -1, dyUp: 0) == [0, 0, 1])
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
precondition(detents.update(x: 0.96) == .major)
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

// A stationary robot must not cause unbounded integration or erase the session.
func checkTrackingLag() {
    let limits = ActionLimits(config: ["vel_frame": "base", "v_max": 0.08, "w_max": 0.5,
                                       "accel_lin": 0.6, "accel_ang": 3.0])!
    let zero = [0.0, 0.0, 0.0]
    let actual = EndEffectorPose(position: zero, quaternion: QuatMath.identity)
    var engine = ActionEngine(limits: limits)
    var spatial = SpatialControl(camera, robot: .zero, speedLimit: 0.08)!
    var trajectory = AttitudeTrajectory(QuatMath.identity)
    for i in 0...300 {
        let t = Double(i) / 30
        let packet = engine.generate(mode: .delta, time: t, actual: actual,
            linear: [1, 0, 0], angular: [0, 0, 1], orientation: nil, position: nil,
            gripper: 0.7, lockXYZ: false)!
        let a = packet["action"] as! [Double]
        precondition(a[0] <= 0.031 && a[5] <= 0.181)
        let pose = CameraPose(time: t, position: SIMD3(0, 0, -0.08), forward: camera.forward)
        precondition(spatial.command(pose, actual: .zero, gain: 1, elapsed: 1.0 / 30, generatePose: true) != nil)
        precondition(spatial.positionGoal[0] <= 0.031)
        trajectory.advance(phone: QuatMath.exp([0, 0, 0.8]), reference: actual.quaternion,
            base: actual.quaternion, gain: 1, locks: 0, elapsed: 1.0 / 30, measured: actual.quaternion)
        precondition(QuatMath.norm(rotationError(trajectory.output, actual.quaternion)) <= 0.181)
        if i == 300 { precondition(a[0] > 0.014 && a[5] > 0.09) }
    }
    precondition(trackingScale([0.04, 0, 0], [-1, 0, 0], limit: 0.03) == 1)
    engine.reset()
    let restarted = engine.generate(mode: .delta, time: 15, actual: actual,
        linear: [1, 0, 0], angular: zero, orientation: nil, position: nil, gripper: 0.7, lockXYZ: false)!
    precondition(Array((restarted["action"] as! [Double]).prefix(6)) == zero + zero)
    let drift = EndEffectorPose(position: [0.15, 0, 0], quaternion: actual.quaternion)
    precondition(engine.generate(mode: .delta, time: 15.03, actual: drift, linear: [1, 0, 0],
        angular: zero, orientation: nil, position: nil, gripper: 0.7, lockXYZ: false) == nil)
}
checkTrackingLag()
print("Tracking lag checks passed")

func checkComfortControls() {
    var stick = SmartStick()
    precondition(stick.pad(0.02, 0.8).direction[1] == 0)
    precondition(stick.pad(0.09, 0.8).direction[1] == 0)
    precondition(stick.pad(0.18, 0.8).direction[1] < 0)
    precondition(stick.pad(0.03, 0.04).magnitude == 0)
    for i in 0...100 {
        let t = Double(i) / 100
        let response = TeleopMath.manualOutput([t, 0, 0], gear: .smart)
        precondition(response[0] >= 0 && response[0] <= t + 1e-10)
    }
    let dt = 1.0 / 30
    var ramp = VelocityRamp()
    let zero = [0.0, 0.0, 0.0]
    var v = zero
    for i in 0..<60 {
        let next = ramp.next(v, [i < 30 ? 0.08 : -0.08, 0, 0], dt: dt, limit: 0.6)
        precondition(abs(next[0] - v[0]) <= 0.6 * dt + 1e-9)
        precondition(abs(next[0]) <= 0.080001)
        v = next
    }
    precondition(v[0] < -0.079)
    precondition(ramp.next(v, zero, dt: dt, limit: 0.6) == zero)
    var filter = AdaptiveMotion()
    var fixed = AdaptiveMotion()
    var masked = AdaptiveMotion()
    var unmasked = AdaptiveMotion()
    var stable = SIMD3<Double>.zero
    var direct = stable
    var suppressed = stable
    var normal = stable
    for i in 0..<120 {
        let x = Double(min(i, 60)) * 0.0005
        let point = SIMD3(x, 0, 0)
        stable = filter.update(point, dt: dt, angular: false, otherSpeed: 0, adaptive: true, assist: true, prediction: 0)
        direct = fixed.update(point, dt: dt, angular: false, otherSpeed: 0, adaptive: false, assist: false, prediction: 0)
        suppressed = masked.update(point, dt: dt, angular: false, otherSpeed: 1, adaptive: false, assist: true, prediction: 0)
        normal = unmasked.update(point, dt: dt, angular: false, otherSpeed: 1, adaptive: false, assist: false, prediction: 0)
    }
    precondition(stable.x > 0 && stable.x < direct.x)
    precondition(abs(direct.x - 0.03) < 0.00036)
    precondition(suppressed.x < normal.x * 0.1)
    var control = SpatialControl(camera, robot: .zero, speedLimit: 0.08)!
    var actual = SIMD3<Double>.zero
    for i in 0..<180 {
        let t = Double(i) * dt
        let offset = min(0.04, t * 0.03)
        let pose = CameraPose(time: t, position: SIMD3(-offset, 0, -offset), forward: camera.forward)
        let cmd = control.command(pose, actual: actual, gain: 1, elapsed: dt, locks: 2,
                                  generatePose: true, smart: true, adaptive: false)!
        precondition(QuatMath.norm(cmd) <= 1.000001 && cmd[1] == 0)
        actual = SIMD3(control.positionGoal[0], control.positionGoal[1], control.positionGoal[2])
    }
    precondition(abs(actual.x - 0.04) < 0.001 && actual.y == 0)
    let start = EndEffectorPose(position: zero, quaternion: QuatMath.exp([0.4, 0, 0]))
    for i in 0..<6 {
        for sign in [-1.0, 1.0] {
            let step = JogStep(actual: start, axis: i, amount: sign * 0.5, time: 1)!
            precondition(!step.reached(start) && step.reached(step.goal))
            if i < 3 {
                precondition(step.goal.position[i] == sign * 0.0005)
            } else {
                let rotation = rotationError(step.goal.quaternion, start.quaternion)
                precondition(abs(rotation[i - 3] - sign * Double.pi / 360) < 1e-8)
                precondition(step.goal.position == zero)
            }
        }
    }
    precondition(JogStep(actual: start, axis: 6, amount: 1, time: 0) == nil)
    precondition(JogStep(actual: start, axis: 0, amount: 50, time: 0) == nil)
}
checkComfortControls()
print("Smart control and jog checks passed")


func checkLiveShifts() {
    var shift = AutoShift()
    for i in 1...60 {
        let before = shift.ratio
        shift.advance(to: 3, dt: 1.0 / 30, seconds: 0.35)
        precondition(shift.ratio >= before && shift.ratio <= 3)
        if i == 1 { precondition(shift.ratio < 1.2) }
    }
    precondition(abs(shift.ratio - 3) < 1e-6)
    shift.advance(to: 0.25, dt: 1.0 / 30, seconds: 0.35)
    precondition(shift.ratio < 3 && shift.ratio > 2.5)
    var fixed = ScaledMotion()
    let point = SIMD3(0.06, -0.01, 0.0)
    precondition(fixed.update(point, ratio: 1) == point)
    precondition(fixed.update(point, ratio: 4) == point)
    precondition(abs(fixed.update(point + SIMD3(0.01, 0, 0), ratio: 2).x - 0.08) < 1e-8)
    var bounded = ScaledMotion()
    let peak = bounded.update(SIMD3(0, 0, 2), ratio: 1, bound: 1.4)
    precondition(abs(peak.z - 1.4) < 1e-9)
    precondition(bounded.update(.zero, ratio: 1, bound: 1.4) == .zero)
    var ruler = RulerDetents()
    precondition(ruler.cross(0.3) == nil)
    precondition(ruler.cross(0.4) == .tick)
    precondition(ruler.cross(0.5) == .major)
    precondition(ruler.cross(0.55) == nil)
    precondition(ruler.cross(1.15) == .unity)
    precondition(ruler.cross(0.9) == .unity)
    let name = UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    var cfg = DriveSettings()
    cfg.turn = 1.75
    cfg.save(defaults)
    precondition(DriveSettings.load(defaults).turn == 1.75)
    cfg.turn = 9
    cfg.save(defaults)
    precondition(DriveSettings.load(defaults).turn == 1)
    let v = DriveSettings.scaled([0.3, 0.4, 0], factor: 4, cap: 0.75)
    precondition(abs(QuatMath.norm(v) - 0.75) < 1e-9)
    precondition(cfg.linearCap(0.06) == 0.06 && cfg.angularCap(0.5) == 0.5)
    var turn = AttitudeTrajectory(QuatMath.identity)
    let phone = QuatMath.exp([0, 0, 0.2])
    for i in 0..<150 {
        let before = turn.output
        turn.advance(phone: phone, reference: QuatMath.identity, base: QuatMath.identity, gain: 1,
                     locks: 0, elapsed: 1.0 / 30, maxSpeed: 0.5, ratio: i < 75 ? 1 : 3)
        precondition(QuatMath.norm(rotationError(turn.output, before)) <= 0.5 / 30 + 1e-8)
        if i > 75 { precondition(QuatMath.norm(rotationError(turn.output, before)) < 1e-6) }
    }
}
checkLiveShifts()
print("Live shift checks passed")
