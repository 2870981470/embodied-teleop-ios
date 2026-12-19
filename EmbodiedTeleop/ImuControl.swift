import Foundation

private typealias Q = QuatMath

func rotationError(_ target: [Double], _ current: [Double]) -> [Double] {
    Q.rotVec(Q.mul(target, Q.conj(current)))
}

private func limited(_ vector: [Double], _ limit: Double) -> [Double] {
    let scale = min(1, limit / max(Q.norm(vector), 1e-12))
    return vector.map { $0 * scale }
}

// Owned exclusively by the motion queue. All intervals use sensor time.
final class MotionFilter {
    private var last = -1.0
    private var filtered = Q.identity
    private var anchor = Q.identity
    private var quiet = 0.0
    private(set) var locked = false
    private(set) var hz = 0.0

    func update(_ raw: [Double], time: Double, speed: Double, acceleration: Double) -> [Double]? {
        let dt = time - last
        guard dt > 0, (0.9...1.1).contains(Q.norm(raw)),
              speed.isFinite, acceleration.isFinite else { return nil }
        last = time
        if dt > 0.12 {
            filtered = raw
            anchor = raw
            locked = false
            quiet = 0
            hz = 0
            return raw
        }
        hz += 0.08 * (1 / dt - hz)
        let drift = Q.norm(rotationError(raw, anchor))
        if speed > (locked ? 0.05 : 0.023) || acceleration > 0.04 || drift > 0.005 {
            anchor = raw
            quiet = 0
            locked = false
        } else {
            quiet += dt
        }
        if !locked {
            let cutoff = min(24, 5 + 14 * speed)
            let alpha = 1 - exp(-2 * Double.pi * cutoff * dt)
            filtered = Q.mul(Q.exp(rotationError(raw, filtered).map { $0 * alpha }), filtered)
            locked = quiet >= 0.15
        }
        return filtered
    }
}

// Advance only on command ticks. A delayed UI tick cannot accumulate travel credit.
struct AttitudeTrajectory {
    private(set) var output: [Double]
    private var velocity = [0.0, 0.0, 0.0]
    init(_ start: [Double]) { output = Q.normalize(start) }

    mutating func advance(phone: [Double], reference: [Double], base: [Double],
                          gain: Double, locks: Int, elapsed: Double) {
        let dt = min(max(elapsed, 0), 0.04)
        let delta = Q.imuBaseDeltaQuat(qPhone0: reference, qPhoneCur: phone)
        var rv = Q.rotVec(delta)
        for i in 0..<3 { rv[i] = locks & (1 << i) == 0 ? rv[i] * gain : 0 }
        let target = Q.mul(Q.exp(limited(rv, 1.4)), base)
        let error = rotationError(target, output)
        let distance = Q.norm(error)
        let accel = 6.0
        let speed = min(1.2, sqrt(2 * accel * distance + pow(accel * dt, 2)) - accel * dt)
        let desired = limited(error.map { $0 * 20 }, max(0, speed))
        let change = limited(zip(desired, velocity).map { $0.0 - $0.1 }, accel * dt)
        velocity = zip(velocity, change).map { $0.0 + $0.1 }
        if distance < 1e-7 && Q.norm(velocity) < 1e-7 { return }
        output = Q.mul(Q.exp(velocity.map { $0 * dt }), output)
    }
}
