import SwiftUI
import AVFoundation
import Vision
import CryptoKit

// MARK: - Models and local account storage

enum Exercise: String, CaseIterable, Identifiable {
    case pushUp = "伏地挺身"
    case curl = "二頭肌彎舉"
    case crunch = "仰臥捲腹"
    var id: String { rawValue }
    var thresholds: (start: CGFloat, finish: CGFloat) {
        switch self {
        case .pushUp: return (155, 95)
        case .curl: return (145, 70)
        case .crunch: return (135, 105)
        }
    }
}

struct UserRecord: Codable {
    var passwordHash: String
    var pushUpReps = 0
    var curlReps = 0
    var crunchReps = 0
    var xp = 0
    var sessions = 0
    var achievements: [String] = []
    var total: Int { pushUpReps + curlReps + crunchReps }
    var level: Int {
        var remaining = xp, level = 1, required = 100
        while remaining >= required {
            remaining -= required
            level += 1
            required = 100 + (level - 1) * 50
        }
        return level
    }
}

@MainActor
final class AccountStore: ObservableObject {
    @Published var username: String?
    @Published var record = UserRecord(passwordHash: "")
    @Published var error = ""
    private let key = "LOG_YI_WAY_USERS_V1"
    private var users: [String: UserRecord] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let value = try? JSONDecoder().decode([String: UserRecord].self, from: data)
            else { return [:] }
            return value
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }
    private func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func signIn(name: String, password: String, create: Bool) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n.count >= 3, password.count >= 4 else {
            error = "帳號至少 3 個字元，密碼至少 4 個字元"
            return false
        }
        var all = users
        if create {
            guard all[n] == nil else { error = "帳號已存在"; return false }
            all[n] = UserRecord(passwordHash: hash(password))
        } else {
            guard let item = all[n], item.passwordHash == hash(password) else {
                error = "帳號或密碼錯誤"; return false
            }
        }
        users = all
        username = n
        record = all[n]!
        error = ""
        return true
    }
    func save() {
        guard let username else { return }
        var all = users
        all[username] = record
        users = all
    }
    func addRep(_ exercise: Exercise) {
        switch exercise {
        case .pushUp: record.pushUpReps += 1
        case .curl: record.curlReps += 1
        case .crunch: record.crunchReps += 1
        }
        record.xp += 10
        let milestones: [(Int, String)] = [(10,"FIRST 10"),(50,"WARRIOR"),(100,"CENTURY"),(250,"ELITE"),(500,"BEAST"),(1000,"LEGEND")]
        for (count, title) in milestones where record.total >= count && !record.achievements.contains(title) {
            record.achievements.append(title)
        }
        save()
    }
}

// MARK: - Rep state machine

final class RepCounter {
    private var stage = 0
    private var startFrames = 0
    private var finishFrames = 0
    func reset() { stage = 0; startFrames = 0; finishFrames = 0 }
    func update(angle: CGFloat, exercise: Exercise) -> Bool {
        let t = exercise.thresholds
        let atStart = angle >= t.start
        let atFinish = angle <= t.finish
        if stage == 0 {
            startFrames = atStart ? startFrames + 1 : 0
            if startFrames >= 2 { stage = 1; finishFrames = 0 }
        } else if stage == 1 {
            finishFrames = atFinish ? finishFrames + 1 : 0
            if finishFrames >= 2 { stage = 2; return true }
        } else if atStart {
            stage = 1; startFrames = 0; finishFrames = 0
        }
        return false
    }
}

// MARK: - Camera + Vision body pose

final class CameraPoseController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var session = AVCaptureSession()
    @Published var angle: CGFloat?
    @Published var tracking = "等待人體"
    @Published var facing: AVCaptureDevice.Position = .front
    @Published var permissionDenied = false
    var onAngle: ((CGFloat) -> Void)?
    private let queue = DispatchQueue(label: "logyiway.camera.queue")
    private let visionQueue = DispatchQueue(label: "logyiway.vision.queue")
    private let request = VNDetectHumanBodyPoseRequest()
    private var configured = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
                DispatchQueue.main.async { self?.permissionDenied = !ok }
                if ok { self?.configureAndRun() }
            }
        default: DispatchQueue.main.async { self.permissionDenied = true }
        }
    }
    private func configureAndRun() {
        queue.async {
            if !self.configured { self.configure(position: self.facing) }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }
    private func configure(position: AVCaptureDevice.Position) {
        session.beginConfiguration()
        session.sessionPreset = .high
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: position)
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration(); return
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: visionQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        if let connection = output.connection(with: .video),
           connection.isVideoOrientationSupported { connection.videoOrientation = .portrait }
        session.commitConfiguration()
        configured = true
    }
    func switchCamera() {
        queue.async {
            self.session.stopRunning()
            self.facing = self.facing == .front ? .back : .front
            self.configured = false
            self.configure(position: self.facing)
            self.session.startRunning()
        }
    }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: facing == .front ? .leftMirrored : .right)
        do {
            try handler.perform([request])
            guard let observation = request.results?.first,
                  let points = try? observation.recognizedPoints(.all) else {
                DispatchQueue.main.async { self.tracking = "未偵測到人體"; self.angle = nil }; return
            }
            let value = self.measure(points)
            DispatchQueue.main.async {
                self.angle = value
                self.tracking = value == nil ? "請調整姿勢與鏡頭" : "TRACKING"
                if let value { self.onAngle?(value) }
            }
        } catch {
            DispatchQueue.main.async { self.tracking = "辨識中…" }
        }
    }
    private func measure(_ p: [VNHumanBodyPoseObservation.JointName: VNRecognizedPoint]) -> CGFloat? {
        func point(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let v = p[name], v.confidence > 0.25 else { return nil }
            return CGPoint(x: v.location.x, y: v.location.y)
        }
        func angle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            let ba = CGVector(dx: a.x-b.x, dy: a.y-b.y)
            let bc = CGVector(dx: c.x-b.x, dy: c.y-b.y)
            let dot = ba.dx*bc.dx + ba.dy*bc.dy
            let den = hypot(ba.dx,ba.dy) * hypot(bc.dx,bc.dy)
            return den > 0 ? acos(max(-1,min(1,dot/den))) * 180 / .pi : 0
        }
        switch selectedExercise {
        case .pushUp:
            guard let s = point(.leftShoulder), let e = point(.leftElbow),
                  let w = point(.leftWrist) else { return nil }
            return angle(s,e,w)
        case .curl:
            guard let s = point(.leftShoulder), let e = point(.leftElbow),
                  let w = point(.leftWrist) else { return nil }
            return angle(s,e,w)
        case .crunch:
            guard let s = point(.leftShoulder), let h = point(.leftHip),
                  let k = point(.leftKnee) else { return nil }
            return angle(s,h,k)
        }
    }
    // Updated by the screen when the selected movement changes.
    var selectedExercise: Exercise = .pushUp
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.previewLayer.session = session }
}
final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

// MARK: - App

@main
struct LogYiWayApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}

struct RootView: View {
    @StateObject private var account = AccountStore()
    var body: some View {
        Group {
            if account.username == nil { LoginView().environmentObject(account) }
            else { TrainingView().environmentObject(account) }
        }.preferredColorScheme(.dark)
    }
}

struct LoginView: View {
    @EnvironmentObject var account: AccountStore
    @State private var name = ""
    @State private var password = ""
    @State private var create = false
    var body: some View {
        ZStack {
            Color(red: 0.025, green: 0.045, blue: 0.08).ignoresSafeArea()
            VStack(spacing: 22) {
                Spacer()
                Text("LOG YI WAY").font(.system(size: 34, weight: .black, design: .rounded)).foregroundStyle(.cyan)
                Text("AI PERFORMANCE SYSTEM").font(.caption).tracking(3).foregroundStyle(.white.opacity(0.55))
                VStack(spacing: 14) {
                    TextField("帳號", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    SecureField("密碼", text: $password).textFieldStyle(.roundedBorder)
                    if !account.error.isEmpty { Text(account.error).foregroundStyle(.red).font(.footnote) }
                    Button(create ? "建立帳號" : "登入") {
                        if account.signIn(name: name, password: password, create: create) { }
                    }.buttonStyle(NeonButton())
                    Button(create ? "已有帳號？登入" : "建立新帳號") { create.toggle(); account.error = "" }
                        .foregroundStyle(.cyan)
                }.padding(22).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
                Spacer()
                Text("LOCAL PROFILE  •  PRIVATE TRAINING DATA").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.35))
            }.padding(24)
        }
    }
}

struct TrainingView: View {
    @EnvironmentObject var account: AccountStore
    @StateObject private var camera = CameraPoseController()
    @State private var exercise: Exercise = .pushUp
    @State private var active = false
    @State private var sessionReps = 0
    @State private var elapsed = 0
    @State private var counter = RepCounter()
    @State private var showPermission = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color(red: 0.025, green: 0.045, blue: 0.08).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("LOG YI WAY").font(.headline.bold()).foregroundStyle(.cyan)
                            Text("AI FITNESS // \(account.username ?? "")").font(.caption2).foregroundStyle(.white.opacity(0.5))
                        }
                        Spacer()
                        Button("登出") { endSession(); camera.stop(); account.username = nil }
                            .font(.caption).foregroundStyle(.cyan)
                    }
                    HStack(spacing: 10) {
                        stat("LEVEL", "\(account.record.level)")
                        stat("TOTAL REPS", "\(account.record.total)")
                        stat("XP", "\(account.record.xp)")
                    }
                    Picker("運動", selection: $exercise) {
                        ForEach(Exercise.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).onChange(of: exercise) { _, newValue in
                        camera.selectedExercise = newValue; counter.reset()
                    }
                    ZStack(alignment: .topTrailing) {
                        CameraPreview(session: camera.session)
                            .frame(height: 340).clipShape(RoundedRectangle(cornerRadius: 20))
                            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.cyan.opacity(0.45), lineWidth: 1))
                        Button { camera.switchCamera() } label: {
                            Label("切換鏡頭", systemImage: "camera.rotate.fill")
                                .font(.caption.bold()).padding(10)
                                .background(.black.opacity(0.65), in: Capsule())
                        }.padding(12)
                        VStack {
                            Spacer()
                            HStack {
                                Text(camera.tracking).font(.caption.bold())
                                Spacer()
                                Text(camera.angle.map { String(format: "%.0f°", $0) } ?? "--°")
                                    .font(.system(.title3, design: .rounded).bold())
                            }.padding(12).background(.black.opacity(0.65))
                        }
                    }
                    HStack(spacing: 10) {
                        stat("SESSION REPS", "\(sessionReps)")
                        stat("TIME", String(format: "%02d:%02d", elapsed/60, elapsed%60))
                    }
                    HStack(spacing: 12) {
                        Button(active ? "訓練中" : "START") { startSession() }
                            .buttonStyle(NeonButton()).disabled(active)
                        Button("END") { endSession() }.buttonStyle(NeonButton()).disabled(!active)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PERSONAL RECORD").foregroundStyle(.cyan).font(.caption.bold())
                        HStack { Text("伏地挺身"); Spacer(); Text("\(account.record.pushUpReps)") }
                        HStack { Text("彎舉"); Spacer(); Text("\(account.record.curlReps)") }
                        HStack { Text("仰臥捲腹"); Spacer(); Text("\(account.record.crunchReps)") }
                        Divider().overlay(.white.opacity(0.2))
                        Text("ACHIEVEMENTS").foregroundStyle(.cyan).font(.caption.bold())
                        Text(account.record.achievements.isEmpty ? "尚未解鎖成就" : account.record.achievements.joined(separator: "  •  "))
                            .font(.caption).foregroundStyle(.white.opacity(0.75))
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                }.padding(16)
            }
        }
        .onAppear {
            camera.selectedExercise = exercise
            camera.onAngle = { value in
                guard active, counter.update(angle: value, exercise: exercise) else { return }
                sessionReps += 1
                account.addRep(exercise)
            }
            camera.start()
        }
        .onDisappear { camera.stop() }
        .onReceive(timer) { _ in if active { elapsed += 1 } }
        .onChange(of: camera.permissionDenied) { _, denied in showPermission = denied }
        .alert("需要相機權限", isPresented: $showPermission) {
            Button("知道了", role: .cancel) {}
        } message: { Text("請到 iPhone 設定中允許 LOG YI WAY 使用相機。") }
    }
    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 5) {
            Text(label).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(.cyan.opacity(0.8))
            Text(value).font(.system(size: 22, weight: .bold, design: .rounded))
        }.frame(maxWidth: .infinity).padding(12).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }
    private func startSession() { active = true; sessionReps = 0; elapsed = 0; counter.reset() }
    private func endSession() {
        if active { account.record.sessions += 1; account.save() }
        active = false; counter.reset()
    }
}

struct NeonButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline.bold()).foregroundStyle(.black)
            .frame(maxWidth: .infinity).padding(14)
            .background(Color.cyan.opacity(configuration.isPressed ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 13))
    }
}
