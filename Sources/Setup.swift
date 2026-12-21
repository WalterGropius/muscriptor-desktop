import AppKit
import SwiftUI

// MARK: - State

/// Installs what the app needs: the MuScriptor runtime, access to the models, and their weights.
@MainActor
final class SetupModel: ObservableObject {
    enum Step: Equatable {
        case todo, waiting, running(SetupProgress), done, failed(SetupFailure)

        var progress: SetupProgress? { if case .running(let p) = self { return p } else { return nil } }
    }

    enum Account: Equatable {
        case none, checking
        /// Token in the keychain. The name is only known right after checking it.
        case saved(name: String?)
        /// `hf auth login` was used on this Mac before.
        case commandLine
    }

    @Published var showing = false
    @Published private(set) var runtime: Step = .todo
    @Published private(set) var models: [ModelSize: Step] = [:]
    @Published private(set) var account: Account = .none
    @Published private(set) var accountFailure: SetupFailure?
    @Published private(set) var access: [ModelSize: ModelAccess] = [:]

    private let settings: Settings
    private let cache = HubCache()
    private var runtimeTask: Task<Void, Never>?
    private var modelTask: (model: ModelSize, task: Task<Void, Never>)?
    private var accessTask: Task<Void, Never>?

    init(settings: Settings) {
        self.settings = settings
        refresh()
        showing = !ready
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.runtimeTask?.cancel()
                self?.modelTask?.task.cancel()
            }
        }
        // Coming back from accepting a license in the browser, or from changing something on disk.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                if self?.showing == true { self?.checkAccess() }
            }
        }
    }

    /// Everything a transcription needs is there.
    var ready: Bool { runtime == .done && models.values.contains(.done) }

    func step(_ m: ModelSize) -> Step { models[m] ?? .todo }

    func show() {
        refresh()
        showing = true
        checkAccess()
    }

    /// Another path was entered in the settings.
    func pathChanged() {
        if runtime.progress == nil { runtime = .todo }
        refresh()
    }

    /// The runtime in use is one the user installed.
    var usesOwnRuntime: Bool { settings.muscriptorPath != ManagedRuntime.standard.muscriptor.path }

    /// Look again at what is on disk. A failed install stays failed until it is retried, since its
    /// files can be there without working.
    func refresh() {
        let installed = MuscriptorInstall(path: settings.muscriptorPath) != nil
        if installed, runtime == .todo { runtime = .done }
        if !installed, runtime == .done { runtime = .todo }
        for m in ModelSize.allCases {
            if cache.hasWeights(m) {
                if step(m).progress == nil { models[m] = .done }
            } else if step(m) == .done {
                models[m] = .todo
            }
        }
        if account == .none || account == .commandLine {
            account = TokenStore.standard.exists ? .saved(name: nil) : cache.loginToken != nil ? .commandLine : .none
        }
    }

    // Runtime ------------------------------------------------------------------

    func installRuntime() {
        guard runtimeTask == nil else { return }
        setRuntime(.running(SetupProgress(fraction: nil, detail: "Starting…")))
        runtimeTask = Task {
            do {
                try await RuntimeInstaller().install { p in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.setRuntime(.running(p)) } }
                }
                settings.muscriptorPath = ManagedRuntime.standard.muscriptor.path
                setRuntime(.done)
            } catch is CancellationError {
                setRuntime(.todo)
            } catch {
                setRuntime(.failed(SetupFailure.from(error)))
            }
            runtimeTask = nil
            refresh()
        }
    }

    func cancelRuntime() { runtimeTask?.cancel() }

    private func setRuntime(_ s: Step) {
        runtime = s
        updateDock()
    }

    // Account ------------------------------------------------------------------

    func saveToken(_ text: String) {
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, account != .checking else { return }
        let before = account
        account = .checking
        accountFailure = nil
        Task {
            do {
                let name = try await HubAPI().userName(token: token)
                try TokenStore.standard.save(token)
                account = .saved(name: name)
                checkAccess()
            } catch {
                account = before
                accountFailure = SetupFailure.from(error)
            }
        }
    }

    func removeToken() {
        TokenStore.standard.delete()
        accountFailure = nil
        account = .none
        refresh()
        checkAccess()
    }

    /// Ask Hugging Face which models this account may download.
    func checkAccess() {
        accessTask?.cancel()
        guard account != .checking else { return }
        let missing = ModelSize.allCases.filter { step($0) != .done && access[$0] != .granted }
        guard account != .none else {
            access = [:]
            return
        }
        guard !missing.isEmpty else { return }
        let token = TokenStore.standard.read() ?? cache.loginToken
        accessTask = Task {
            for m in missing {
                // Offline or similar: say nothing here, the download itself will explain.
                guard let result = try? await HubAPI().access(to: m, token: token), !Task.isCancelled else { continue }
                access[m] = result
                accountFailure = result == .signedOut ? SetupFailure(.badToken) : nil
            }
        }
    }

    // Models -------------------------------------------------------------------

    func download(_ m: ModelSize) {
        switch step(m) {
        case .todo, .failed: break
        default: return
        }
        models[m] = .waiting
        downloadNext()
    }

    func cancelDownload(_ m: ModelSize) {
        if modelTask?.model == m { modelTask?.task.cancel() } else if step(m) == .waiting { models[m] = .todo }
    }

    private func downloadNext() {
        guard modelTask == nil, let m = ModelSize.allCases.first(where: { step($0) == .waiting }) else { return }
        guard let python = MuscriptorInstall(path: settings.muscriptorPath)?.python else {
            models[m] = .failed(SetupFailure(.other, detail: "Models can't be downloaded with this muscriptor install. "
                                                 + "Install the app's own runtime in step 1."))
            return downloadNext()
        }
        setModel(m, .running(SetupProgress(fraction: nil, detail: "Connecting…")))
        let token = TokenStore.standard.read()
        modelTask = (m, Task {
            do {
                try await ModelDownloader(python: python).download(m, token: token) { p in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.setModel(m, .running(p)) } }
                }
                setModel(m, .done)
                // Don't leave a model selected that would have to be downloaded first.
                if let selected = ModelSize(rawValue: settings.model), step(selected) != .done { settings.model = m.rawValue }
            } catch is CancellationError {
                setModel(m, .todo)
            } catch {
                let failure = SetupFailure.from(error)
                switch failure.kind {
                case .license: access[m] = .licenseNeeded
                case .signedOut, .badToken: accountFailure = failure
                default: break
                }
                setModel(m, .failed(failure))
            }
            modelTask = nil
            downloadNext()
        })
    }

    private func setModel(_ m: ModelSize, _ s: Step) {
        models[m] = s
        updateDock()
    }

    private func updateDock() {
        let running = [runtime.progress] + ModelSize.allCases.map { step($0).progress }
        DockProgress.shared.update(setup: running.compactMap { $0 }.first.map { $0.fraction ?? 0 })
    }
}

// MARK: - Setup screen

struct SetupView: View {
    @EnvironmentObject var setup: SetupModel
    @State private var token = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(setup.ready ? "MuScriptor is ready" : "Set up MuScriptor").font(.system(size: 30, design: .serif))
                    Text("The app needs the MuScriptor runtime and at least one model. Both are free, and after this "
                         + "everything runs on your Mac.")
                        .font(.system(size: 12.5)).foregroundColor(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 6)

                runtimeCard
                accountCard
                modelsCard

                HStack {
                    Spacer()
                    if setup.ready {
                        PillButton(title: "Continue", icon: "arrow.right", primary: true) { setup.showing = false }
                    } else {
                        Button("Skip for now") { setup.showing = false }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundColor(Theme.muted)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 640)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .onAppear { setup.checkAccess() }
    }

    // 1. Runtime

    private var runtimeCard: some View {
        SetupCard(number: 1, title: "MuScriptor runtime", done: setup.runtime == .done) {
            switch setup.runtime {
            case .done:
                HStack {
                    note(setup.usesOwnRuntime ? "Using your own install." : "Installed.")
                    Spacer()
                    Button(setup.usesOwnRuntime ? "Install the app's own" : "Reinstall") { setup.installRuntime() }.controlSize(.small)
                }
            case .running(let p):
                StepProgress(progress: p) { setup.cancelRuntime() }
            case .failed(let f):
                FailureNote(failure: f)
                PillButton(title: "Try again", icon: "arrow.clockwise", primary: true) { setup.installRuntime() }
            case .todo, .waiting:
                note("Installs MuScriptor with its own copy of Python, about 1 GB, in the app's Application Support folder. "
                     + "Nothing else on your Mac is changed.")
                PillButton(title: "Install", icon: "arrow.down.circle", primary: true) { setup.installRuntime() }
                note("Already have it? Enter its path under Settings → Advanced.")
            }
        }
    }

    // 2. License and login

    private var accountCard: some View {
        SetupCard(number: 2, title: "Hugging Face account", done: accountDone) {
            note("The models are published on Hugging Face under the CC BY-NC 4.0 license: free for non-commercial use, "
                 + "and only for music you have the rights to transcribe. You need a free account there and have to accept "
                 + "the license once for each model you want.")
            HStack(spacing: 8) {
                ForEach(ModelSize.allCases) { m in
                    LinkButton(title: "\(m.name) license", url: m.page, done: setup.access[m] == .granted || setup.step(m) == .done)
                }
            }

            switch setup.account {
            case .saved(let name):
                HStack {
                    note(name.map { "Logged in as \($0)." } ?? "Your access token is saved in your keychain.")
                    Spacer()
                    Button("Remove token") { setup.removeToken() }.controlSize(.small)
                }
            case .commandLine:
                note("This Mac is already logged in to Hugging Face, so no token is needed here.")
            case .none, .checking:
                note("Then create an access token of type “Read” and paste it here. It is stored in your keychain.")
            }
            if let f = setup.accountFailure { FailureNote(failure: f) }
            if !accountDone {
                HStack(spacing: 8) {
                    SecureField("hf_…", text: $token)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                        .onSubmit { setup.saveToken(token) }
                    PillButton(title: "Log in", icon: "key.fill", primary: true) { setup.saveToken(token) }
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || setup.account == .checking)
                }
                HStack(spacing: 8) {
                    LinkButton(title: "Create a token", url: URL(string: "https://huggingface.co/settings/tokens/new?tokenType=read")!)
                    if setup.account == .checking { ProgressView().controlSize(.small) }
                }
            }
        }
        .onChange(of: setup.account) { account in
            if case .saved = account { token = "" }
        }
    }

    private var accountDone: Bool {
        guard setup.accountFailure == nil else { return false }
        switch setup.account { case .saved, .commandLine: return true; default: return false }
    }

    // 3. Models

    private var modelsCard: some View {
        SetupCard(number: 3, title: "Models", done: setup.models.values.contains(.done)) {
            note("Download at least one. You can add others later from the settings.")
            ForEach(ModelSize.allCases) { ModelRow(model: $0) }
        }
    }

    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 12)).foregroundColor(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ModelRow: View {
    @EnvironmentObject var setup: SetupModel
    let model: ModelSize

    private var step: SetupModel.Step { setup.step(model) }
    private var needsLicense: Bool { setup.access[model] == .licenseNeeded }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).font(.system(size: 13, weight: .medium))
                    Text("\(formatBytes(model.bytes)) · \(model.parameters) parameters · \(model.blurb)")
                        .font(.system(size: 11)).foregroundColor(Theme.muted)
                }
                Spacer()
                switch step {
                case .done:
                    Label("Downloaded", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundColor(Theme.ok)
                case .waiting:
                    Text("Waiting…").font(.system(size: 12)).foregroundColor(Theme.muted)
                    Button("Cancel") { setup.cancelDownload(model) }.controlSize(.small)
                case .running:
                    EmptyView()
                case .todo, .failed:
                    if case .failed = step {
                        PillButton(title: "Try again", icon: "arrow.clockwise") { setup.download(model) }.disabled(!canDownload)
                    } else {
                        PillButton(title: "Download", icon: "arrow.down.circle") { setup.download(model) }.disabled(!canDownload)
                    }
                }
            }
            if case .running(let p) = step { StepProgress(progress: p) { setup.cancelDownload(model) } }
            if case .failed(let f) = step {
                FailureNote(failure: f)
            } else if needsLicense, step == .todo {
                Text("Accept the license for this model first, then come back here.")
                    .font(.system(size: 11)).foregroundColor(Theme.accent2)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
    }

    private var canDownload: Bool { setup.runtime == .done && setup.account != .none && setup.account != .checking }
}

private struct SetupCard<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(done ? AnyShapeStyle(Theme.ok.opacity(0.18)) : AnyShapeStyle(Theme.surface2))
                    if done {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(Theme.ok)
                    } else {
                        Text("\(number)").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.muted)
                    }
                }
                .frame(width: 22, height: 22)
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
    }
}

private struct StepProgress: View {
    let progress: SetupProgress
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let f = progress.fraction {
                ProgressBar(value: f).frame(height: 5)
            } else {
                ProgressView().progressViewStyle(.linear).tint(Theme.accent).frame(height: 5)
            }
            HStack {
                Text(progress.detail).font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.muted).lineLimit(1)
                Spacer()
                if let f = progress.fraction {
                    Text("\(Int(f * 100))%").font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.muted)
                }
                Button("Cancel", action: cancel).controlSize(.small)
            }
        }
    }
}

private struct FailureNote: View {
    let failure: SetupFailure
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundColor(Theme.red)
            Text(failure.message).font(.system(size: 12)).foregroundColor(Theme.content)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LinkButton: View {
    let title: String
    let url: URL
    var done = false
    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11.5, weight: .medium))
                Image(systemName: done ? "checkmark" : "arrow.up.right").font(.system(size: 9, weight: .bold))
                    .foregroundColor(done ? Theme.ok : Theme.muted)
            }
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(Theme.surface2))
            .overlay(Capsule().stroke(Theme.lineStrong))
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
    }
}
