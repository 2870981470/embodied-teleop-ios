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
    private var adaptiveMotion = AdaptiveMotion()
    private var scaled = ScaledMotion()
    private var velocity = [0.0, 0.0, 0.0]
    init(_ start: [Double]) { output = Q.normalize(start) }

    var speed: Double { Q.norm(velocity) }
    mutating func hold() { velocity = [0, 0, 0] }

    mutating func advance(phone: [Double], reference: [Double], base: [Double],
                          gain: Double, locks: Int, elapsed: Double, maxSpeed: Double = 1.2, maxAccel: Double = 6, measured: [Double]? = nil,
                          smart: Bool = false, adaptive: Bool = true, assist: Bool = true,
                          translationSpeed: Double = 0, prediction: Double = 0, ratio: Double = 1) {
        let dt = min(max(elapsed, 0), 0.04)
        let delta = Q.imuBaseDeltaQuat(qPhone0: reference, qPhoneCur: phone)
        var rv = Q.rotVec(delta)
        if smart {
            let sample = SIMD3(rv[0], rv[1], rv[2])
            let v = adaptiveMotion.update(sample, dt: dt, angular: true, otherSpeed: translationSpeed,
                                          adaptive: adaptive, assist: assist, prediction: prediction)
            rv = [v.x, v.y, v.z]
        }
        for i in 0..<3 { rv[i] = locks & (1 << i) == 0 ? rv[i] * gain : 0 }
        let adjusted = scaled.update(SIMD3(rv[0], rv[1], rv[2]), ratio: ratio, bound: 1.4)
        let target = Q.mul(Q.exp([adjusted.x, adjusted.y, adjusted.z]), base)
        let error = rotationError(target, output)
        let distance = Q.norm(error)
        let accel = min(6.0, maxAccel)
        let speed = min(1.2, maxSpeed, sqrt(2 * accel * distance + pow(accel * dt, 2)) - accel * dt)
        let desired = limited(error.map { $0 * 20 }, max(0, speed))
        let change = limited(zip(desired, velocity).map { $0.0 - $0.1 }, accel * dt)
        velocity = zip(velocity, change).map { $0.0 + $0.1 }
        if distance < 1e-7 && Q.norm(velocity) < 1e-7 { return }
        if let actual = measured {
            let scale = trackingScale(rotationError(output, actual), velocity, limit: 0.18)
            velocity = velocity.map { $0 * scale }
        }
        output = Q.mul(Q.exp(velocity.map { $0 * dt }), output)
    }
}

// Calibration tolerates normal handheld tremor independently of the output lock.
struct CalibrationWindow {
    private var start: Double?
    private var reference = QuatMath.identity
    private var last = -1.0
    private var samples: [[Double]] = []
    var ready: Bool {
        guard let start = start else { return false }
        return samples.count >= 6 && last - start >= 0.16
    }

    mutating func push(_ q: [Double], time: Double, speed: Double, acceleration: Double) {
        if time <= last || time - last > 0.12 || QuatMath.norm(rotationError(q, reference)) > 0.01 {
            self = CalibrationWindow()
        }
        guard speed < 0.10, acceleration < 0.07 else {
            self = CalibrationWindow()
            return
        }
        if start == nil { start = time; reference = q }
        last = time
        samples.append(q)
        if samples.count > 16 { samples.removeFirst() }
    }

    var mean: [Double]? {
        guard ready else { return nil }
        var result = samples[0]
        for (i, q) in samples.enumerated().dropFirst() {
            let step = rotationError(q, result).map { $0 / Double(i + 1) }
            result = QuatMath.mul(QuatMath.exp(step), result)
        }
        return result
    }
}
