//
//  AccountSwitcherView.swift
//  LiveContainerSwiftUI
//
//  Custom account switcher: three named containers for one guest app,
//  each in its own multitask window. Silent-audio keepalive (here in
//  the host, and in LiveProcess for each guest) stops iOS 27.3 from
//  reclaiming the guest when the host backgrounds. A toggle switches
//  to classic full-screen launch as a fallback.
//

import SwiftUI
import AVFoundation

struct AccountSwitcherView: View {
    @EnvironmentObject var sharedModel: SharedModel

    @State private var launchingName: String?
    @State private var errorInfo = ""
    @State private var errorShow = false
    @State private var refreshTick = 0
    // Classic launch is only a fallback; multitask is the default.
    @AppStorage("accountSwitcherClassic") private var useClassic = false
    private var useMultitask: Bool { !useClassic }

    // Display name + deterministic keychain group id per account.
    private static let accounts: [(name: String, folderName: String, keychainGroupId: Int, color: Color)] = [
        ("吉伊", "Muse-chiikawa", 101, .pink),
        ("乌萨奇", "Muse-usagi", 102, .yellow),
        ("小八", "Muse-hachiware", 103, .blue),
    ]

    private static let guestBundleId = "com.facebook.hatch"

    private var guestModel: LCAppModel? {
        sharedModel.apps.first { $0.bundleIdentifier == Self.guestBundleId }
            ?? sharedModel.hiddenApps.first { $0.bundleIdentifier == Self.guestBundleId }
    }

    var body: some View {
        NavigationView {
            Group {
                if let model = guestModel {
                    accountList(model: model)
                } else {
                    notImportedView
                }
            }
            .navigationTitle("小新切号")
        }
        .navigationViewStyle(.stack)
        .alert("出错了", isPresented: $errorShow) {
            Button("好", action: {})
        } message: {
            Text(errorInfo)
        }
        .onAppear {
            KeepAlive.shared.start()
            Self.enableTerminatedRecoveryDefaults()
            if let model = guestModel {
                Self.ensureContainers(model: model)
                refreshTick += 1
            }
        }
        .onChange(of: sharedModel.apps.count) { _ in
            if let model = guestModel {
                Self.ensureContainers(model: model)
                refreshTick += 1
            }
        }
    }

    private var notImportedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.3.sequence.fill")
                .font(.system(size: 52))
                .foregroundColor(.secondary)
            Text("还没导入 Muse")
                .font(.title3.bold())
            Text("先到「应用」页导入解密好的 Muse 包，\n回来这里就能切号了。")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
            Button("去应用页导入") {
                sharedModel.selectedTab = "apps"
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private func accountList(model: LCAppModel) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(Self.accounts, id: \.name) { account in
                    accountCard(model: model, account: account)
                }
                Toggle("经典启动（兜底，回来要大退）", isOn: $useClassic)
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)
                Text(useMultitask
                     ? "点哪个号就进哪个号，三个号可以同时开着。\n关掉窗口或最小化就回到这里，不用大退。"
                     : "点哪个号就进哪个号。\n想换号就大退（上滑杀掉小新切号）再打开，\n回来还是这个切号页。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
            .padding()
        }
        .id(refreshTick)
    }

    private func accountCard(model: LCAppModel,
                             account: (name: String, folderName: String, keychainGroupId: Int, color: Color)) -> some View {
        let container = model.uiContainers.first { $0.name == account.name }
        let isRunning = container.map { MultitaskManager.isUsing(container: $0.folderName) } ?? false
        let isLaunching = launchingName == account.name

        return Button {
            launch(model: model, accountName: account.name)
        } label: {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(account.color.opacity(0.25))
                        .frame(width: 60, height: 60)
                    Text(String(account.name.prefix(1)))
                        .font(.title.bold())
                        .foregroundColor(account.color)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.name)
                        .font(.title2.bold())
                        .foregroundColor(.primary)
                    Text(isLaunching ? "正在打开…" : (isRunning ? "已打开，点我切过去" : "点我打开"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if isLaunching {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right")
                        .foregroundColor(.secondary)
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .cornerRadius(16)
        }
        .buttonStyle(.plain)
        .disabled(launchingName != nil)
    }

    private func launch(model: LCAppModel, accountName: String) {
        Self.ensureContainers(model: model)
        guard let container = model.uiContainers.first(where: { $0.name == accountName }) else {
            errorInfo = "找不到「\(accountName)」的容器，先去应用页看一下 Muse 的容器设置。"
            errorShow = true
            return
        }
        if !useMultitask {
            // Classic launch: make the target container the selected and
            // default one so the guest boots into this account.
            model.uiSelectedContainer = container
            model.appInfo.dataUUID = container.folderName
            model.uiDefaultDataFolder = container.folderName
        }
        launchingName = accountName
        Task {
            do {
                try await model.runApp(multitask: useMultitask, containerFolderName: container.folderName)
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            launchingName = nil
            refreshTick += 1
        }
    }

    // MARK: - Container preset / claim

    /// Make sure the three named containers exist.
    /// - Existing named containers are left untouched.
    /// - A single unnamed container (name == folderName) with no named
    ///   containers yet is claimed by renaming it to 乌萨奇, keeping its
    ///   folder and keychain group so any existing login survives.
    /// - Missing containers are created with deterministic keychain
    ///   group ids (falling back to a free id on collision).
    static func ensureContainers(model: LCAppModel) {
        // Muse must never be forced into classic mode. Multitask
        // windows follow the switcher toggle (off by default on
        // iOS 27.3, where backgrounding stops the guest process).
        if model.uiClassicMode {
            model.uiClassicMode = false
        }
        let wantMultitask = !UserDefaults.standard.bool(forKey: "accountSwitcherClassic")
        let specified: MultitaskSpecified = wantMultitask ? .yes : .no
        if model.uiIsMultitaskModeSpecificed != specified {
            model.uiIsMultitaskModeSpecificed = specified
        }

        let accountNames = accounts.map(\.name)
        let hasNamed = model.uiContainers.contains { accountNames.contains($0.name) }

        if !hasNamed, model.uiContainers.count == 1,
           let only = model.uiContainers.first, only.name == only.folderName {
            // Claim: rename only, never move or recreate the folder.
            let existingGroupId = only.keychainGroupId
            only.name = "乌萨奇"
            model.appInfo.containers = model.uiContainers
            if existingGroupId >= 0 {
                only.makeLCContainerInfoPlist(appIdentifier: model.bundleIdentifier,
                                              keychainGroupId: existingGroupId)
            }
        }

        var changed = false
        for account in accounts where !model.uiContainers.contains(where: { $0.name == account.name }) {
            // Claim by deterministic folderName if the name was changed;
            // rename only, never touch folder or keychain group.
            if let existing = model.uiContainers.first(where: { $0.folderName == account.folderName }) {
                existing.name = account.name
                changed = true
                continue
            }
            var folderName = account.folderName
            var suffix = 2
            while model.uiContainers.contains(where: { $0.folderName == folderName }) {
                folderName = "\(account.folderName)-\(suffix)"
                suffix += 1
            }
            let container = LCContainer(folderName: folderName, name: account.name,
                                        isShared: model.uiIsShared,
                                        isolateAppGroup: true,
                                        spoofIdentifierForVendor: true)
            // Re-assign so didSet generates the spoofed vendor identifier.
            container.spoofIdentifierForVendor = true
            model.uiContainers.append(container)
            let usedGroupIds = Set(model.uiContainers.map(\.keychainGroupId))
            var groupId = account.keychainGroupId
            if usedGroupIds.contains(groupId) {
                groupId = (0..<SharedModel.keychainAccessGroupCount)
                    .first { !usedGroupIds.contains($0) } ?? account.keychainGroupId
            }
            container.makeLCContainerInfoPlist(appIdentifier: model.bundleIdentifier,
                                               keychainGroupId: groupId)
            changed = true
        }

        if changed {
            model.appInfo.containers = model.uiContainers
        }
        // Repair pass: guarantee true keychain isolation.
        // - Plist may be missing at the current containerURL (e.g. after
        //   converting to Shared App the folder moves to the app group);
        //   a missing plist makes the guest fall back to keychain group
        //   0, shared by every container -> accounts bleed into each other.
        // - Duplicate or invalid group ids get reassigned to the
        //   account's deterministic id (or a free one).
        var seenGroupIds = Set<Int>()
        for account in accounts {
            guard let container = model.uiContainers.first(where: { $0.name == account.name }) else { continue }
            container.reloadInfoPlist()
            var groupId = container.keychainGroupId
            if groupId <= 0 || seenGroupIds.contains(groupId) {
                groupId = account.keychainGroupId
                if seenGroupIds.contains(groupId) {
                    groupId = (1..<SharedModel.keychainAccessGroupCount)
                        .first { !seenGroupIds.contains($0) } ?? account.keychainGroupId
                }
            }
            seenGroupIds.insert(groupId)
            container.isolateAppGroup = true
            container.spoofIdentifierForVendor = true
            container.makeLCContainerInfoPlist(appIdentifier: model.bundleIdentifier,
                                               keychainGroupId: groupId)
        }

        if model.uiSelectedContainer == nil {
            model.uiSelectedContainer = model.uiContainers.first
        }
        if model.appInfo.dataUUID == nil, let first = model.uiContainers.first {
            model.appInfo.dataUUID = first.folderName
            model.uiDefaultDataFolder = first.folderName
        }
    }
}


// MARK: - Silent audio keepalive (host)

/// Plays a looping silent buffer so iOS treats this process as an
/// active audio app and does not reclaim it (or, via the matching
/// keepalive in LiveProcess, the multitask guests) in background.
/// Requires the `audio` UIBackgroundMode, already declared.
final class KeepAlive {
    static let shared = KeepAlive()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.ended.rawValue else { return }
            self?.restart()
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.restart() }
        restart()
    }

    private func restart() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        if !engine.attachedNodes.contains(player) {
            engine.attach(player)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            engine.connect(player, to: engine.mainMixerNode, format: format)
            let frames: AVAudioFrameCount = 44100
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            buffer.frameLength = frames // zero-filled = silence
            player.scheduleBuffer(buffer, at: nil, options: .loops)
        }
        if !engine.isRunning { try? engine.start() }
        if !player.isPlaying { player.play() }
    }
}

extension AccountSwitcherView {
    /// Default-on: skip the terminated screen and auto-restart the
    /// guest, unless the user explicitly turned them off in settings.
    static func enableTerminatedRecoveryDefaults() {
        let defaults = LCUtils.appGroupUserDefault
        for key in ["LCSkipTerminatedScreen", "LCRestartTerminatedApp"] {
            if defaults.object(forKey: key) == nil {
                defaults.set(true, forKey: key)
            }
        }
    }
}
