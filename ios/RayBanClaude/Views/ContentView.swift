import SwiftUI
import AVFoundation

struct ContentView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var textInput = ""
    @State private var hasRequestedPermissions = false
    @State private var showKeyboard = false
    @FocusState private var textFieldFocused: Bool

    var body: some View {
        layeredContent
            .sheet(item: messageDraftBinding) { draft in
                MessageComposeView(draft: draft) { viewModel.phoneActions.messageDraft = nil }
                    .ignoresSafeArea()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(viewModel: viewModel, rayBanManager: viewModel.rayBanManager, modeManager: viewModel.modeManager)
            }
            .alert("Pair with PC?", isPresented: pairingBinding) {
                Button("Pair") { viewModel.confirmPairing() }
                Button("Cancel", role: .cancel) { viewModel.pendingPairing = nil }
            } message: {
                Text(pairingMessage)
            }
            .onChange(of: viewModel.notice) { _, notice in hideNoticeLater(notice) }
            .onAppear {
                // Default: the iPhone may lock – the app keeps listening through the glasses (pocket mode)
                UIApplication.shared.isIdleTimerDisabled = viewModel.config.keepScreenOn
                if DemoMode.showSettings { showSettings = true }
            }
            .onChange(of: viewModel.config.keepScreenOn) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .onChange(of: scenePhase) { _, phase in viewModel.scenePhaseChanged(phase) }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .task { await requestPermissionsAndConnect() }
    }

    // MARK: - Layout

    private var layeredContent: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, AppMetrics.screenPadding)
                .padding(.vertical, 8)
            if !viewModel.phoneActions.timers.isEmpty {
                TimersBar(timers: viewModel.phoneActions.timers) { viewModel.phoneActions.cancel($0) }
                    .padding(.bottom, 8)
            }
            cameraCard
            conversation
            cardsSection.padding(.horizontal, AppMetrics.screenPadding)
            bottomControls
                .padding(.horizontal, AppMetrics.screenPadding)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .background(Color.appBackground)
        .animation(.easeInOut(duration: 0.25), value: visibleMessages.count)
        .animation(.easeInOut(duration: 0.2), value: viewModel.state)
        .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage)
        .animation(.easeInOut(duration: 0.2), value: viewModel.pendingPermission)
        .animation(.easeInOut(duration: 0.2), value: showKeyboard)
    }

    private var visibleMessages: [TranscriptMessage] {
        DemoMode.showEmpty ? [] : viewModel.transcript
    }

    private var needsPairing: Bool {
        !viewModel.canTalk && !viewModel.config.isConfigured && !viewModel.config.hasDirectKey
    }

    /// Why the glasses can't take photos right now, if there is a reason
    private var glassesProblem: String? {
        guard !DemoMode.isActive, viewModel.canTalk, viewModel.activeFrameSource == .rayBan,
              case .error(let message) = viewModel.frameSourceStatus else { return nil }
        return "Glasses camera: \(message)"
    }

    @ViewBuilder
    private var conversation: some View {
        if !visibleMessages.isEmpty {
            TranscriptView(messages: visibleMessages, fileRequest: viewModel.bridge.fileRequest)
        } else if needsPairing {
            centered { pairingHint }
        } else {
            centered { welcome }
        }
    }

    /// Centered when there is room, scrollable with large text or the keyboard open
    private func centered<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let inner = content()
        return GeometryReader { geometry in
            ScrollView {
                inner
                    .padding(.horizontal, AppMetrics.screenPadding)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var welcome: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("What can I help with?")
                    .font(.title.weight(.semibold))
                Text(viewModel.activeFrameSource == .rayBan
                     ? "Ask about anything you can see."
                     : "Point your iPhone at something and ask.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                ForEach(viewModel.modeManager.activeMode.quickActions.prefix(3), id: \.self) { action in
                    Button {
                        haptic(.light)
                        Task { await viewModel.sendText(action) }
                    } label: {
                        Text(action)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Color.appSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .disabled(!viewModel.canTalk)
        }
        .frame(maxWidth: 360)
    }

    private var cardsSection: some View {
        VStack(spacing: 10) {
            if let confirmation = viewModel.phoneActions.confirmation {
                ActionConfirmationCard(confirmation: confirmation,
                                       onSelect: { viewModel.confirmAction($0) },
                                       onCancel: { viewModel.dismissAction() })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let request = viewModel.pendingPermission {
                PermissionCard(request: request) { allow in
                    Task { await viewModel.answerPermission(request, allow: allow) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let glassesProblem { noticeBanner(glassesProblem) }
            if let code = viewModel.codeToast { codeToastBanner(code) }
            if let notice = viewModel.notice { noticeBanner(notice) }
            if let error = viewModel.errorMessage { errorBanner(error) }
        }
    }

    // MARK: - Bindings and flows

    private var messageDraftBinding: Binding<MessageDraft?> {
        Binding(get: { viewModel.phoneActions.messageDraft }, set: { viewModel.phoneActions.messageDraft = $0 })
    }

    private var pairingBinding: Binding<Bool> {
        Binding(get: { viewModel.pendingPairing != nil }, set: { if !$0 { viewModel.pendingPairing = nil } })
    }

    private var pairingMessage: String {
        let host = viewModel.pendingPairing?.host ?? ""
        let port = viewModel.pendingPairing.map { String($0.port) } ?? ""
        return "RayBan Claude will connect to \(host):\(port). Only confirm if you just scanned the QR code in your own dashboard."
    }

    private func hideNoticeLater(_ notice: String?) {
        guard notice != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if viewModel.notice == notice { viewModel.notice = nil }
        }
    }

    private func requestPermissionsAndConnect() async {
        guard !hasRequestedPermissions, !DemoMode.isActive else { return }
        hasRequestedPermissions = true
        if await viewModel.speechManager.requestAuthorization() {
            await viewModel.connect()
        } else {
            viewModel.errorMessage = "Microphone/speech recognition not allowed – enable it in iOS Settings"
        }
    }

    // MARK: - Camera

    /// Small live picture – only while a camera is really on
    @ViewBuilder
    private var cameraCard: some View {
        if DemoMode.isActive {
            if !DemoMode.showEmpty { framed(DemoSceneView()) }
        } else if viewModel.activeFrameSource == .iPhone {
            framed(CameraPreviewView(session: viewModel.cameraManager.captureSession))
        } else {
            RayBanCard(rayBanManager: viewModel.rayBanManager)
        }
    }

    private func framed<Content: View>(_ content: Content) -> some View {
        content.modifier(CameraCardFrame())
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                haptic(.light)
                showSettings = true
            } label: {
                roundIcon("gearshape")
            }
            .accessibilityLabel("Settings")

            Spacer(minLength: 0)

            VStack(spacing: 2) {
                modeMenu
                connectionLine
            }

            Spacer(minLength: 0)

            Button {
                haptic(.medium)
                viewModel.resetConversation()
            } label: {
                roundIcon("square.and.pencil")
            }
            .accessibilityLabel("New conversation")
        }
    }

    private func roundIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .background(Color.appSurface, in: Circle())
    }

    private var modeMenu: some View {
        Menu {
            Picker("Mode", selection: modeBinding) {
                ForEach(viewModel.modeManager.visibleModes) { mode in
                    Label(mode.name, systemImage: mode.icon).tag(mode.id)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(modeTitle).font(.headline)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
        .accessibilityLabel("Mode: \(viewModel.modeManager.activeMode.name)")
    }

    private var modeTitle: String {
        let mode = viewModel.modeManager.activeMode
        return mode.id == VisionMode.general.id ? "Claude" : mode.name
    }

    private var modeBinding: Binding<String> {
        Binding(get: { viewModel.modeManager.activeMode.id }, set: { id in
            guard let mode = viewModel.modeManager.visibleModes.first(where: { $0.id == id }) else { return }
            haptic(.light)
            viewModel.modeManager.setActiveMode(mode)
        })
    }

    private var connectionLine: some View {
        HStack(spacing: 5) {
            Circle().fill(routeColor).frame(width: 7, height: 7)
            Text(routeLabel)
            if viewModel.activeFrameSource == .rayBan {
                BatteryBadge(rayBanManager: viewModel.rayBanManager)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var pairingHint: some View {
        VStack(spacing: 16) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.appAccent)
            Text("Pair with your PC").font(.title2.weight(.semibold))
            Text("Start RayBan Claude on your PC, then scan the code on its screen with the iPhone camera.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
    }

    // MARK: - Messages from the app

    private func codeToastBanner(_ code: DetectedCode) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(code.typeLabel).font(.footnote).foregroundStyle(.secondary)
                Text(code.value).font(.subheadline).lineLimit(2)
            }
            Spacer()
            Button { viewModel.copyCodeToClipboard(code) } label: {
                Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Copy code")
            Button { viewModel.sendCodeToChat(code) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Send code to Claude")
        }
        .appCard()
    }

    private func noticeBanner(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(.red)
            Text(error).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { viewModel.errorMessage = nil } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Dismiss message")
        }
        .appCard()
    }

    // MARK: - Input

    private var textInputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $textInput, axis: .vertical)
                .lineLimit(1...4)
                .focused($textFieldFocused)
                .onSubmit(sendTextInput)
                .padding(.vertical, 12)
            Button(action: sendTextInput) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
            }
            .disabled(textInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding(.bottom, 7)
            .accessibilityLabel("Send")
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func sendTextInput() {
        let text = textInput
        textInput = ""
        haptic(.light)
        Task { await viewModel.sendText(text) }
    }

    private var bottomControls: some View {
        VStack(spacing: 14) {
            if showKeyboard { textInputBar }
            stateLine
            HStack {
                sideButton(showKeyboard ? "keyboard.chevron.compact.down" : "keyboard",
                           label: showKeyboard ? "Hide keyboard" : "Type a message") {
                    showKeyboard.toggle()
                    textFieldFocused = showKeyboard
                }
                Spacer()
                micButton
                Spacer()
                sideButton(viewModel.activeFrameSource.icon,
                           label: "Switch camera, currently \(viewModel.activeFrameSource.rawValue)") {
                    viewModel.activeFrameSource = viewModel.activeFrameSource == .iPhone ? .rayBan : .iPhone
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func sideButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            haptic(.light)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: AppMetrics.sideButton, height: AppMetrics.sideButton)
                .background(Color.appSurface, in: Circle())
        }
        .accessibilityLabel(label)
    }

    /// What the app is doing, or the words it is hearing right now
    private var stateLine: some View {
        Text(viewModel.currentTranscription.isEmpty ? stateText : viewModel.currentTranscription)
            .font(.body.weight(.medium))
            .foregroundStyle(viewModel.currentTranscription.isEmpty ? Color.secondary : Color.primary)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .frame(maxWidth: .infinity)
    }

    private var stateText: String {
        switch viewModel.state {
        case .disconnected: return needsPairing ? "Not paired yet" : "Tap to connect"
        case .idle: return "Tap to talk"
        case .standby: return "Say “Hey Claude”"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Tap to stop"
        }
    }

    private var micButton: some View {
        Button {
            haptic(viewModel.state == .speaking ? .rigid : .medium)
            if viewModel.state == .speaking {
                viewModel.interruptSpeaking()
            } else if viewModel.canTalk {
                viewModel.toggleListening()
            } else {
                Task { await viewModel.connect() }
            }
        } label: {
            ZStack {
                Circle().fill(micButtonColor)
                if viewModel.isProcessing && viewModel.state == .thinking {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Image(systemName: micButtonIcon)
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: AppMetrics.micButton, height: AppMetrics.micButton)
            .background { if viewModel.state == .listening { ListeningPulse(color: micButtonColor) } }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(micAccessibilityLabel)
    }

    // MARK: - Helpers

    private var micButtonColor: Color {
        switch viewModel.state {
        case .listening: return .red
        case .thinking, .speaking: return .appAccent
        default: return viewModel.canTalk ? .appAccent : Color(uiColor: .systemGray)
        }
    }

    private var micButtonIcon: String {
        switch viewModel.state {
        case .listening: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "stop.fill"
        case .disconnected: return "wifi.slash"
        case .idle, .standby: return "mic.fill"
        }
    }

    private var micAccessibilityLabel: String {
        switch viewModel.state {
        case .listening: return "Stop listening"
        case .speaking: return "Interrupt speech"
        case .disconnected: return "Connect"
        case .standby: return "Speak – or just say \"Hey Claude\""
        default: return "Speak"
        }
    }

    private var routeColor: Color {
        switch viewModel.route {
        case .pc, .direct: return .green
        case .none: return .red
        }
    }

    private var routeLabel: String {
        switch viewModel.route {
        case .pc: return viewModel.viaTailscale ? "Connected, away from home" : "Connected"
        case .direct: return "Connected without PC"
        case .none: return "Not connected"
        }
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

// MARK: - Approval card (permission relay)

struct PermissionCard: View {
    let request: PermissionRequest
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow this?").font(.headline)
                Text("Claude wants to use \(request.toolName).").font(.subheadline).foregroundStyle(.secondary)
            }
            if !request.description.isEmpty {
                Text(request.description).font(.subheadline)
            }
            if !request.inputPreview.isEmpty {
                Text(request.inputPreview)
                    .font(.footnote.monospaced())
                    .lineLimit(4)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.appField, in: RoundedRectangle(cornerRadius: AppMetrics.fieldRadius, style: .continuous))
            }
            HStack(spacing: 10) {
                Button("Don’t Allow") { answer(false) }.buttonStyle(CardButtonStyle())
                Button("Allow") { answer(true) }.buttonStyle(CardButtonStyle(filled: true))
            }
            Text("Or say “Yes” or “No”.").font(.footnote).foregroundStyle(.secondary)
        }
        .appCard()
    }
}

// MARK: - Microphone is listening

/// Pulsing ring while the microphone is open (stands still with "Reduce Motion")
struct ListeningPulse: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color.opacity(0.25))
            .frame(width: AppMetrics.micButton, height: AppMetrics.micButton)
            .scaleEffect(pulse ? 1.45 : 1.0)
            .opacity(pulse ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion else { return }
                pulse = false
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
            }
    }
}

// MARK: - iPhone camera preview

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {}

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass is set to AVCaptureVideoPreviewLayer above
            layer as! AVCaptureVideoPreviewLayer // swiftlint:disable:this force_cast
        }
    }
}

// MARK: - Glasses preview

/// Rounded frame around the live picture
struct CameraCardFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous))
            .padding(.horizontal, AppMetrics.screenPadding)
            .padding(.bottom, 8)
    }
}

/// Picture from the glasses, only while their camera is on.
/// Separate subview so that only it is redrawn on every video frame.
struct RayBanCard: View {
    @ObservedObject var rayBanManager: RayBanManager

    var body: some View {
        if rayBanManager.latestImage != nil {
            RayBanVideoView(rayBanManager: rayBanManager).modifier(CameraCardFrame())
        }
    }
}

struct BatteryBadge: View {
    @ObservedObject var rayBanManager: RayBanManager

    var body: some View {
        if let battery = rayBanManager.batteryLevel {
            Label("\(battery)%", systemImage: "eyeglasses")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(battery < 15 ? Color.red : Color.secondary)
                .accessibilityLabel("Glasses battery \(battery) percent")
        }
    }
}

struct RayBanVideoView: UIViewRepresentable {
    @ObservedObject var rayBanManager: RayBanManager

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.backgroundColor = .secondarySystemBackground
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }

    /// Called on every new frame (this used to run on a display link,
    /// which created a task per screen frame).
    func updateUIView(_ uiView: UIImageView, context: Context) {
        uiView.image = rayBanManager.latestImage
    }
}


// MARK: - Running timers

struct TimersBar: View {
    let timers: [RunningTimer]
    let onCancel: (RunningTimer) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(timers) { timer in
                    Button { onCancel(timer) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: timer.isAlarm ? "alarm.fill" : "timer")
                            Text(timer.label).lineLimit(1)
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(Self.remaining(until: timer.fireDate, now: context.date, isAlarm: timer.isAlarm))
                                    .monospacedDigit()
                            }
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).opacity(0.6)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .background(Color.appSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(timer.isAlarm ? "Alarm" : "Timer") \(timer.label), tap to delete")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    static func remaining(until date: Date, now: Date, isAlarm: Bool) -> String {
        if isAlarm {
            return date.formatted(date: .omitted, time: .shortened)
        }
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Confirmation before call, message, navigation

struct ActionConfirmationCard: View {
    let confirmation: ActionConfirmation
    let onSelect: (ActionConfirmation.Option) -> Void
    let onCancel: () -> Void

    private var icon: String {
        switch confirmation.kind {
        case .call: return "phone.fill"
        case .message: return "message.fill"
        case .navigate: return "map.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(confirmation.title, systemImage: icon).font(.headline)
            if case .message(let text) = confirmation.kind {
                Text("“\(text)”").font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }
            ForEach(confirmation.options) { option in
                Button(option.label) { onSelect(option) }.buttonStyle(CardButtonStyle(filled: true))
            }
            Button("Cancel", action: onCancel).buttonStyle(CardButtonStyle())
            if confirmation.options.count == 1 {
                Text("Or say “Yes” or “No”.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .appCard()
    }
}
