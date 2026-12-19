import Foundation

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
