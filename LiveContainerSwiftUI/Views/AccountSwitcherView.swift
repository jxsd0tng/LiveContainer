//
//  AccountSwitcherView.swift
//  LiveContainerSwiftUI
//
//  Custom account switcher: three named containers for one guest app.
//  Default launch is classic (full-screen guest, kill process to come
//  back) because multitask windows get stopped on iOS 27.3 when the
//  host backgrounds. A toggle can re-enable multitask windows.
//

import SwiftUI

struct AccountSwitcherView: View {
    @EnvironmentObject var sharedModel: SharedModel

    @State private var launchingName: String?
    @State private var errorInfo = ""
    @State private var errorShow = false
    @State private var refreshTick = 0
    // Off by default: multitask windows are stopped by iOS 27.3.
    @AppStorage("accountSwitcherMultitask") private var useMultitask = false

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
                Toggle("多任务窗口模式", isOn: $useMultitask)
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
        let wantMultitask = UserDefaults.standard.bool(forKey: "accountSwitcherMultitask")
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
        if model.uiSelectedContainer == nil {
            model.uiSelectedContainer = model.uiContainers.first
        }
        if model.appInfo.dataUUID == nil, let first = model.uiContainers.first {
            model.appInfo.dataUUID = first.folderName
            model.uiDefaultDataFolder = first.folderName
        }
    }
}
