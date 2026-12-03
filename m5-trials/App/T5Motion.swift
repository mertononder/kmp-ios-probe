import CoreLocation
import CoreMotion

/// T5: what Core Motion and the compass report on the simulator, and whether updates arrive for 3 s at 50 Hz.
enum T5 {
    static let manager = CMMotionManager()
    static var motionSamples = 0
    static var accelSamples = 0
    static var gyroSamples = 0
    static var errors: [String] = []

    static func start() {
        let m = manager
        Log.say("isDeviceMotionAvailable=\(m.isDeviceMotionAvailable) isAccelerometerAvailable=\(m.isAccelerometerAvailable) isGyroAvailable=\(m.isGyroAvailable) isMagnetometerAvailable=\(m.isMagnetometerAvailable)")
        Log.say("CLLocationManager.headingAvailable=\(CLLocationManager.headingAvailable()) availableAttitudeReferenceFrames=\(CMMotionManager.availableAttitudeReferenceFrames().rawValue) CMAltimeter.isRelativeAltitudeAvailable=\(CMAltimeter.isRelativeAltitudeAvailable())")
        m.deviceMotionUpdateInterval = 1.0 / 50
        m.accelerometerUpdateInterval = 1.0 / 50
        m.gyroUpdateInterval = 1.0 / 50
        m.startDeviceMotionUpdates(to: .main) { data, error in
            if data != nil { motionSamples += 1 }
            if let error { errors.append("deviceMotion: \(error)") }
        }
        m.startAccelerometerUpdates(to: .main) { data, error in
            if data != nil { accelSamples += 1 }
            if let error { errors.append("accelerometer: \(error)") }
        }
        m.startGyroUpdates(to: .main) { data, error in
            if data != nil { gyroSamples += 1 }
            if let error { errors.append("gyro: \(error)") }
        }
        Log.say("started: isDeviceMotionActive=\(m.isDeviceMotionActive) isAccelerometerActive=\(m.isAccelerometerActive) isGyroActive=\(m.isGyroActive)")
        after(3) {
            m.stopDeviceMotionUpdates()
            m.stopAccelerometerUpdates()
            m.stopGyroUpdates()
            Log.say("after 3 s at 50 Hz: deviceMotion samples=\(motionSamples) accelerometer samples=\(accelSamples) gyro samples=\(gyroSamples) lastDeviceMotion=\(m.deviceMotion == nil ? "nil" : "set") errors=\(errors)")
            Log.say("VERDICT T5 PASS facts recorded: deviceMotionAvailable=\(m.isDeviceMotionAvailable) magnetometerAvailable=\(m.isMagnetometerAvailable) headingAvailable=\(CLLocationManager.headingAvailable()) deviceMotionSamples3s=\(motionSamples)")
        }
    }
}
