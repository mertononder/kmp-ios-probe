import AVFoundation
import MediaPlayer

/// T2: AVPlayer on an HTTPS HLS audio stream under a non-mixable playback session, with Now Playing and remote commands.
/// Streams: Apple's public HLS examples (developer.apple.com "HTTP Live Streaming examples").
enum T2 {
    static let streams: [(String, String)] = [
        ("apple-bipbop-audio-only", "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/gear0/prog_index.m3u8"),
        ("apple-bipbop-adv-fmp4", "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"),
    ]
    static var player: AVPlayer?
    static var results: [String] = []
    static var commandHits: [String] = []
    static var firstPlaying: Double?
    static var startTime: Double?

    static func start() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            Log.say("setCategory(.playback, options: []) OK; category=\(session.category.rawValue) options=\(session.categoryOptions.rawValue)")
        } catch {
            Log.say("setCategory FAILED \(error)")
        }
        do {
            try session.setActive(true)
            Log.say("setActive(true) OK")
        } catch {
            Log.say("setActive FAILED \(error)")
        }
        let outputs = session.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }
        Log.say("route outputs=\(outputs) otherAudioPlaying=\(session.isOtherAudioPlaying) sampleRate=\(session.sampleRate) outputVolume=\(session.outputVolume)")

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in commandHits.append("play"); player?.play(); return .success }
        center.pauseCommand.addTarget { _ in commandHits.append("pause"); player?.pause(); return .success }
        center.nextTrackCommand.addTarget { _ in commandHits.append("next"); return .success }
        center.previousTrackCommand.addTarget { _ in commandHits.append("previous"); return .success }
        center.togglePlayPauseCommand.addTarget { _ in commandHits.append("toggle"); return .success }
        Log.say("remote commands registered: play=\(center.playCommand.isEnabled) pause=\(center.pauseCommand.isEnabled) next=\(center.nextTrackCommand.isEnabled) previous=\(center.previousTrackCommand.isEnabled)")

        let p = AVPlayer()
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        play(index: 0)
    }

    static func play(index: Int) {
        guard index < streams.count, let p = player else {
            finish()
            return
        }
        let (name, urlString) = streams[index]
        let item = AVPlayerItem(url: URL(string: urlString)!)
        p.replaceCurrentItem(with: item)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Sample Station",
            MPMediaItemPropertyArtist: "Probe",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
        Log.say("[\(name)] nowPlayingInfo set, keys=\(MPNowPlayingInfoCenter.default().nowPlayingInfo?.count ?? 0); play() \(urlString)")
        let t0 = Date()
        p.play()
        firstPlaying = nil
        startTime = nil
        for second in 1...14 {
            after(Double(second)) {
                let s = Date().timeIntervalSince(t0)
                let now = p.currentTime().seconds
                if p.timeControlStatus == .playing && firstPlaying == nil {
                    firstPlaying = s
                    startTime = now
                }
                let event = item.accessLog()?.events.last
                let bytes: Int64 = event?.numberOfBytesTransferred ?? -1
                let rawBitrate: Double = event?.indicatedBitrate ?? -1
                let bitrate: Double = rawBitrate.isFinite ? rawBitrate : -1
                let wait: String = p.reasonForWaitingToPlay?.rawValue ?? "-"
                let err: String = item.error.map { "\($0)" } ?? "-"
                let shownTime: Double = now.isNaN ? -1 : now
                Log.say("[\(name)] t=\(Int(s)) s itemStatus=\(item.status.rawValue) timeControlStatus=\(p.timeControlStatus.rawValue) rate=\(p.rate) wait=\(wait) currentTime=\(String(format: "%.2f", shownTime)) bytes=\(bytes) bitrate=\(Int(bitrate)) error=\(err)")
                if second == 9 {
                    // Exercise pause/play the way the remote command handlers do.
                    p.pause()
                    Log.say("[\(name)] pause(): rate=\(p.rate) timeControlStatus=\(p.timeControlStatus.rawValue)")
                    p.play()
                    Log.say("[\(name)] play(): rate=\(p.rate) timeControlStatus=\(p.timeControlStatus.rawValue)")
                }
                if second == 14 {
                    let advanced = (startTime.map { now - $0 }) ?? 0
                    let ok = firstPlaying != nil && advanced > 2
                    let first: String = firstPlaying.map { String(Int($0)) } ?? "never"
                    let err: String = item.error.map { "\($0)" } ?? "-"
                    let verdict: String = ok ? "PASS" : "FAIL"
                    let line = "\(verdict) \(name) firstPlayingAt=\(first) s currentTimeAdvanced=\(String(format: "%.2f", advanced)) s finalStatus=\(p.timeControlStatus.rawValue) rate=\(p.rate) itemError=\(err)"
                    results.append(line)
                    Log.say("VERDICT T2-stream \(line)")
                    after(1) { play(index: index + 1) }
                }
            }
        }
    }

    static func finish() {
        player?.pause()
        let anyPass = results.contains { $0.hasPrefix("PASS") }
        Log.say("remote command hits (none expected without a remote)=\(commandHits)")
        Log.say("VERDICT T2 \(anyPass ? "PASS" : "FAIL") playback started on \(results.filter { $0.hasPrefix("PASS") }.count) of \(results.count) streams")
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
