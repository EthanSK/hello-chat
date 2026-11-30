import Foundation

// Native bridge identity accompanies fresh status and the same confirmed Play.
// Its instance changes on bridge restart; PID alone is never that lifetime. — GPT-6.1 Sol
struct VideoMusicBridgeIdentity: Equatable {
    let instance: UUID
    let pid: Int32
    init?(instance: Any?, pid: Any?) {
        guard let instance = VideoMusicResumeContext.uuid(instance),
              let pid = VideoMusicResumeContext.integer(pid), pid > 0, pid <= Int(Int32.max) else { return nil }
        self.instance = instance; self.pid = Int32(pid)
    }
}

// One bounded read request, never an instruction to operate Spotify or a video.
// The bridge owns this wire; its ordinary Play keeps its original expiry. — GPT-6.1 Sol
struct VideoMusicObservationRequest {
    static let notification = VideoMusicWireContract.requestNotification
    static let response = VideoMusicWireContract.observationNotification
    let id: UUID
    let bridge: VideoMusicBridgeIdentity
    let issuedAt: Int
    let expiresAt: Int
    init?(fields: [AnyHashable: Any], now: Int) {
        guard VideoMusicResumeContext.integer(fields["protocolVersion"]) == VideoMusicWireContract.protocolVersion,
              let id = VideoMusicResumeContext.uuid(fields["requestId"]),
              let bridge = VideoMusicBridgeIdentity(instance: fields["bridgeInstanceId"], pid: fields["bridgePid"]),
              let issued = VideoMusicResumeContext.integer(fields["issuedAt"]), issued > 0, issued <= now,
              let expires = VideoMusicResumeContext.integer(fields["expiresAt"]), expires > now,
              expires > issued, expires - issued <= VideoMusicResumeContext.actionLifetime,
              let purpose = fields["purpose"] as? String, ["seed", "play"].contains(purpose),
              purpose != "play" || VideoMusicResumeContext.uuid(fields["playRequestId"]) != nil else { return nil }
        self.id = id; self.bridge = bridge; issuedAt = issued; expiresAt = expires
    }
}

// Event-driven provider snapshots, using the existing serial Spotify reader.
// One read is in flight and bursts coalesce into one following read; every actual
// change advances sequence BEFORE coalescing so lost intermediate states remain
// visible as a gap. Command cancellation uses a separate counter. — GPT-6.1 Sol
@MainActor final class VideoMusicObservation {
    enum State: String { case playing, paused, stopped, notRunning, unknown }
    struct Snapshot { let state: State; let fingerprint: String?; let observedAt: Int }
    struct Access {
        let now: () -> Int
        let probe: (@escaping @MainActor (VideoMusicBridgeIdentity?) -> Void) -> Void
        let bridgeIsCurrent: (VideoMusicBridgeIdentity) -> Bool
        let read: (_ before: Int, _ completion: @escaping @MainActor (Snapshot) -> Void) -> Void
        let publish: ([String: Any]) -> Void
    }
    private let access: Access
    private let observerPID: Int32
    private var instance = UUID()
    private var sequence = 0
    private var generation: UInt64 = 0
    private var enabled = false
    private var running = false
    private var needsSeed = false
    private var requests: [VideoMusicObservationRequest] = []
    private var seen: [UUID] = []

    init(observerPID: Int32 = ProcessInfo.processInfo.processIdentifier, access: Access) {
        self.observerPID = observerPID; self.access = access
    }
    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value; generation &+= 1
        requests.removeAll(); needsSeed = value
        if value { instance = UUID(); sequence = 0; seen.removeAll() }
        pump()
    }
    func providerChanged() {
        guard enabled else { return }
        if sequence == SpotifyMusicIdentityContract.maximumSafeInteger {
            instance = UUID(); sequence = 0
        } else { sequence += 1 }
        needsSeed = true; pump()
    }
    func refresh() { guard enabled else { return }; needsSeed = true; pump() }
    func receive(_ fields: [AnyHashable: Any]) {
        guard enabled, let request = VideoMusicObservationRequest(fields: fields, now: access.now()),
              !seen.contains(request.id), requests.count < 8 else { return }
        seen.append(request.id); if seen.count > 128 { seen.removeFirst() }
        requests.append(request); pump()
    }

    private func pump() {
        guard enabled, !running, needsSeed || !requests.isEmpty else { return }
        running = true
        let currentGeneration = generation
        let currentSequence = sequence
        let currentInstance = instance
        let seed = needsSeed; needsSeed = false
        let batch = requests; requests.removeAll()
        access.probe { [weak self] bridge in
            guard let self else { return }
            guard self.enabled, self.generation == currentGeneration,
                  let bridge, self.access.bridgeIsCurrent(bridge) else { self.finished(); return }
            let now = self.access.now()
            let eligible = batch.filter { $0.bridge == bridge && $0.expiresAt > now }
            guard seed || !eligible.isEmpty else { self.finished(); return }
            let deadline = eligible.map(\.expiresAt).min() ?? now + VideoMusicResumeContext.actionLifetime
            // observedAt belongs to the actual read, never the earlier event/probe.
            let observedAt = self.access.now()
            guard observedAt < deadline else { self.finished(); return }
            self.access.read(deadline) { [weak self] snapshot in
                guard let self else { return }
                defer { self.finished() }
                guard self.enabled, self.generation == currentGeneration,
                      self.sequence == currentSequence, self.instance == currentInstance,
                      self.access.now() < deadline, self.access.bridgeIsCurrent(bridge),
                      snapshot.observedAt >= observedAt, snapshot.observedAt <= self.access.now() else { return }
                var fields: [String: Any] = ["protocolVersion": VideoMusicWireContract.protocolVersion,
                    "bridgeInstanceId": bridge.instance.uuidString, "observerInstanceId": currentInstance.uuidString,
                    "observerPid": Int(self.observerPID), "observationSequence": currentSequence,
                    "observedAt": snapshot.observedAt, "state": snapshot.state.rawValue]
                if let fingerprint = snapshot.fingerprint, SpotifyMusicIdentity.isFingerprint(fingerprint) {
                    fields["spotifyFingerprint"] = fingerprint
                } else if [.playing, .paused, .stopped].contains(snapshot.state) {
                    fields["state"] = State.unknown.rawValue
                }
                if seed { self.access.publish(fields) }
                for request in eligible where request.expiresAt > self.access.now() {
                    var correlated = fields; correlated["requestId"] = request.id.uuidString
                    self.access.publish(correlated)
                }
            }
        }
    }
    private func finished() { running = false; pump() }
}

// The receiver only forwards an explicit read request. It is created by normal
// app bootstrap, never by a fixture model or a settings preview. — GPT-6.1 Sol
final class DistributedVideoMusicObservationRequests: NSObject {
    private let receive: @MainActor ([AnyHashable: Any]) -> Void
    init(receive: @escaping @MainActor ([AnyHashable: Any]) -> Void) {
        self.receive = receive
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(request(_:)),
            name: Notification.Name(VideoMusicObservationRequest.notification), object: nil, suspensionBehavior: .deliverImmediately)
    }
    @objc private func request(_ notification: Notification) {
        guard let fields = notification.userInfo else { return }
        Task { @MainActor [weak self] in self?.receive(fields) }
    }
    deinit { DistributedNotificationCenter.default().removeObserver(self) }
}
