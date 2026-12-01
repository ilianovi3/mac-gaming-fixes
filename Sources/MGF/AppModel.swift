import AppKit
import CoreAudio
import MGFCore
import Observation
import ServiceManagement

let repoURL = URL(string: "https://github.com/ilianovi3/mac-gaming-fixes")!
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"

enum Category: String, CaseIterable {
    case network, audio, graphics, input
    var title: String {
        switch self {
        case .network: return L("network")
        case .audio: return L("audio")
        case .graphics: return L("graphics")
        case .input: return L("input")
        }
    }
}

enum FeatureID: String, CaseIterable, Identifiable {
    case regsave, wifi, audioBuffer, chromium, fkeys, audioDevices
    var id: String { rawValue }
    static let fixes: [FeatureID] = [.regsave, .wifi, .audioBuffer, .chromium]
}

struct Feature: Identifiable {
    struct Measure { let label: String, unit: String, before: Double, after: Double }
    /// Evidence for a fix that has no number to show: the programs it was checked on and what each is built with.
    struct Checks { struct Item { let name: String, via: String }; let label: String, items: [Item] }
    struct Change: Hashable { let tag: String, path: String, note: String }

    let id: FeatureID
    let category: Category
    let icon: String
    let slug: String        // article file name
    let title: String
    let useCase: String     // the symptom it is for, in plain words
    let description: String
    let meta: String        // one line under the article title
    var measure: Measure?
    var checks: Checks?
    var isFix: Bool { FeatureID.fixes.contains(id) }
    /// The page its card lives on: fixes patch CrossOver, tools change macOS settings.
    var home: AppModel.Screen { isFix ? .fixes : .tools }

    // computed, not stored: the strings follow the language picked in settings
    static var all: [Feature] { [
        Feature(id: .regsave, category: .network, icon: "save-off", slug: "registry-save-deferral", title: L("registry save deferral"),
                useCase: L("for online games that hitch every 30 seconds: the net jitter graph spikes and the game catches up in one jump."),
                description: L("wine rewrites its 12 mb registry every 30 s and freezes the whole bottle for ~240 ms while it does. this holds the save back while a game runs and lets it through when the bottle is idle or exits."),
                meta: L("network · patches bin/wineserver · active after the bottle restarts"),
                measure: Measure(label: L("longest stall"), unit: L("ms"), before: 264, after: 10)),
        Feature(id: .wifi, category: .network, icon: "wifi", slug: "low-latency-wifi", title: L("low-latency wi-fi"),
                useCase: L("for playing over wi-fi: the game shows constant net jitter although the connection itself is fine."),
                description: L("the wi-fi chip holds packets for up to 25 ms unless a socket asks for real-time service, and wine never asks. this tags every udp socket in the bottle, so game traffic skips the hold-off."),
                meta: L("network · same wrapper as registry save deferral · active after the bottle restarts"),
                measure: Measure(label: L("median to router"), unit: L("ms"), before: 8.7, after: 3.8)),
        Feature(id: .audioBuffer, category: .audio, icon: "audio-lines", slug: "audio-buffer-fix", title: L("audio buffer fix"),
                useCase: L("for crackling game sound and a choppy voice in voice chat, when your headphones or mic cannot run at 96 khz."),
                description: L("coreaudio hands wine blocks that outlast its 10 ms period at 44.1 and 48 khz, so playback crackles and the mic drops ~7 % of its audio. this asks for a 5.3 ms buffer at any sample rate. no 96 khz device needed."),
                meta: L("audio · patches winecoreaudio.so · active for games started after applying"),
                measure: Measure(label: L("silence inserted"), unit: "%", before: 6.3, after: 0.1)),
        Feature(id: .chromium, category: .graphics, icon: "app-window", slug: "chromium-blank-window", title: L("blank window fix"),
                useCase: L("for rpg maker games, electron apps and browsers that open an empty window: the title bar is there, the picture never comes."),
                description: L("chromium draws through a second process, and under crossover that process crashes the moment it presents into a window it does not own. this makes the app draw inside its own process."),
                meta: L("graphics · wraps ntdll.so · active for apps started after applying"),
                checks: Checks(label: L("checked on"), items: [.init(name: L("rpg maker mz game"), via: "nw.js"),
                                                               .init(name: "vortex 2.6", via: "electron"), .init(name: "edge 155", via: "chromium")])),
        Feature(id: .fkeys, category: .input, icon: "keyboard", slug: "function-keys", title: L("function keys"),
                useCase: L("for games that use f1–f12: press them without holding fn, and get brightness and volume keys back after the match."),
                description: L("switches the top row between f1–f12 and brightness or media keys at once, no logout. turn it on by hand, or let it follow the apps you pick and macos game mode."),
                meta: L("input · changes a macos setting · takes effect immediately")),
        Feature(id: .audioDevices, category: .audio, icon: "headphones", slug: "audio-devices", title: L("audio devices"),
                useCase: L("for picking headphones and a microphone before a match without opening system settings."),
                description: L("sets the system output and microphone without a trip to system settings, and the mic input level. warns when a bluetooth mic would drop your headphones to phone quality."),
                meta: L("audio · changes macos defaults · takes effect immediately")),
    ] }
    static func get(_ id: FeatureID) -> Feature { all.first { $0.id == id }! }
}

struct Settings: Codable, Equatable {
    var crossoverPath = ""                           // empty: look in the usual places
    var morePaths: [String]?                         // more bundles that get the same fixes (say, a preview build next to the stable one)
    var logPath = "~/Library/Logs/mgf/regsave.log"   // empty: no log
    var busyCpu = 5.0                                // percent of one core
    var udpClass = 3                                 // 3 interactive video, 4 voice
    var ioMs = 5.33
    var reapply = true
    var language: String?                            // "en" or "ru"; nil follows macos
    var fkeysTriggers: [String] = []
    var fkeysApps: Bool?                             // follow the app list; nil counts as on
    var fkeysGameMode = false
    var wanted: [String]?                            // fixes to keep applied; nil until the disk has been looked at
    var setupDone: Bool?                             // nil until the first-run setup has been finished
    var setupStep: Int?                              // where the setup stands: it survives the relaunch macos asks for
    var updates: Bool?                               // look for a new release when the app opens; nil counts as on

    static func load() -> Settings {
        UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "settings") }
}

@MainActor @Observable final class AppModel {
    enum Screen: Equatable { case fixes, tools, settings, article(FeatureID) }
    enum Confirm { case apply, revert }
    /// What is known about a newer release: never asked, asking, answered (at launch or just now), no answer.
    enum UpdateCheck { case none, running, atLaunch, justNow, failed }

    var screen: Screen = .fixes
    var category: Category?
    var settingsTab = "paths"
    var settings = Settings.load() { didSet { if live, settings != oldValue { settings.save() } } }
    var confirm: Confirm?
    var permissionNeeded = false                    // macos refused a write into crossover: explain how to allow it
    var log: [TermLine] = []
    var toasts: [Toast] = []

    // what the system looks like right now
    private(set) var crossovers: [CrossOver] = []  // every bundle the fixes go into; the first is the one picked in settings
    var crossover: CrossOver? { crossovers.first }
    private(set) var wineserver: WineserverConfig?
    private(set) var audioFix: Double?
    private(set) var chromiumFix = false
    private(set) var canPatch: Bool?                // app management: macos lets us write into crossover. nil until asked
    private(set) var pending: Set<FeatureID> = []   // changed while Wine was running: waits for a restart
    // Only what the window shows is observed, and only assigned when it changes: the process list as a
    // whole churns every couple of seconds and would redraw the window each time.
    private(set) var wineNames: Set<String> = []    // .exe processes running under Wine
    private(set) var appNames: Set<String> = []     // ordinary apps, by executable name
    private(set) var wineRunning = false
    private(set) var gameModeOn = false
    private(set) var fkeysOn = false
    private(set) var devices: [AudioDevice] = []
    private(set) var outputID: AudioDeviceID?
    private(set) var inputID: AudioDeviceID?
    private(set) var inputVolume: Double?
    private(set) var loginItem = false
    private(set) var busy = false

    // the app's own update
    var release: Release?                           // a release newer than this build
    var updateDialog = false
    var updateCheck = UpdateCheck.none
    private(set) var updateLog: [TermLine] = []     // the install as it runs; empty until it is started
    private(set) var updating = false
    private(set) var updateFailed = false

    /// false while rendering snapshots and in a dry run: read the system, never change it, settings included.
    @ObservationIgnored let live: Bool
    @ObservationIgnored private let processList = ProcessList()
    @ObservationIgnored private let processQueue = DispatchQueue(label: "mgf.processes")
    @ObservationIgnored private var gameMode: GameMode?
    @ObservationIgnored private var auto = AutoSwitch()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var reapplied = false
    @ObservationIgnored private var runningNames: Set<String> = []

    init(live: Bool = true) {
        self.live = live
        locateCrossOver()
        refreshFixes()
        adoptDiskState()
        fkeysOn = FunctionKeys.isOn
        refreshAudio()
        loginItem = SMAppService.mainApp.status == .enabled
        gameMode = GameMode { [weak self] on in self?.gameModeOn = on; self?.evaluateTriggers() }
        gameModeOn = gameMode?.isOn ?? false
        take(processList.snapshot())
        refreshApps()
        reportStatus()
        guard live else { return }
        AudioSystem.observe { [weak self] in self?.refreshAudio() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFixes(); self?.refreshAudio() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshApps() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        evaluateTriggers()
        if !inSetup, settings.updates ?? true { checkForUpdate() }
    }

    // MARK: derived state

    /// The fixes page, narrowed by the category picked in the sidebar.
    var shownFixes: [Feature] { Feature.all.filter { $0.isFix && (category == nil || $0.category == category) } }
    var tools: [Feature] { Feature.all.filter { !$0.isFix } }
    /// The sidebar page the current screen belongs to: an article belongs to its feature's page.
    var page: Screen { if case .article(let id) = screen { return Feature.get(id).home }; return screen }
    var appliedFixes: [FeatureID] { FeatureID.fixes.filter(isApplied) }
    var missingFixes: [FeatureID] { FeatureID.fixes.filter { !isApplied($0) } }
    /// Steam itself, not its helpers (steamwebhelper.exe can stay behind for hours after Steam quits):
    /// the Windows client under Wine, and the native macOS client.
    var steamWine: Bool { wineNames.contains { $0.lowercased() == "steam.exe" } }
    var steamNative: Bool { appNames.contains("steam_osx") }
    var steamRunning: Bool { steamWine || steamNative }
    var payload: URL { Bundle.module.resourceURL!.appendingPathComponent("Payload") }
    private var fixes: FixSet? { crossovers.isEmpty ? nil : FixSet(crossovers: crossovers, payload: payload) }

    func isApplied(_ id: FeatureID) -> Bool {
        switch id {
        case .regsave: return (wineserver?.busyCpu ?? 0) > 0
        case .wifi: return (wineserver?.udpService ?? 0) != 0
        case .audioBuffer: return audioFix != nil
        case .chromium: return chromiumFix
        case .fkeys: return fkeysOn
        case .audioDevices: return true
        }
    }

    /// What these fixes write, bundle by bundle, with the files each bundle really has: a preview build
    /// has two servers and two unix library directories. Both network fixes share the wrapper.
    func changes(for ids: [FeatureID]) -> [(crossover: CrossOver, files: [Feature.Change])] {
        crossovers.map { crossover in
            let files = (ids.contains(.regsave) || ids.contains(.wifi) ? crossover.wineserverFiles : []) + (ids.contains(.audioBuffer) ? crossover.audioFiles : [])
                + (ids.contains(.chromium) ? crossover.chromiumFiles : [])
            return (crossover, files.map { file in
                switch file.kind {
                case .wrapper: Feature.Change(tag: "WRAP", path: file.path, note: L("original kept as %@", (file.path as NSString).lastPathComponent + ".orig"))
                case .serverCopy: Feature.Change(tag: "NEW", path: file.path, note: L("ad hoc signed copy the wrapper runs"))
                case .library: Feature.Change(tag: "NEW", path: file.path, note: L("injected into wineserver"))
                case .driverCopy: Feature.Change(tag: "NEW", path: file.path, note: L("copy the wrapper loads"))
                case .setting: Feature.Change(tag: "NEW", path: file.path, note: L("buffer length for the wrapper"))
                }
            })
        }
    }

    /// Wine helpers nobody would pick as "the game".
    private static let plumbing: Set<String> = ["explorer.exe", "services.exe", "winedevice.exe", "plugplay.exe", "svchost.exe", "rpcss.exe", "winewrapper.exe",
        "conhost.exe", "start.exe", "wineboot.exe", "steamwebhelper.exe", "steamservice.exe", "gameoverlayui.exe", "gameoverlayui64.exe", "tabtip.exe"]

    /// Running things worth offering as a trigger: Wine .exe files and ordinary apps.
    var triggerCandidates: [(name: String, isWine: Bool)] {
        let wine = wineNames.filter { !Self.plumbing.contains($0.lowercased()) }.map { (name: $0, isWine: true) }
        let apps = appNames.subtracting(wineNames).map { (name: $0, isWine: false) }
        return (wine.sorted { $0.name.lowercased() < $1.name.lowercased() } + apps.sorted { $0.name.lowercased() < $1.name.lowercased() })
            .filter { !settings.fkeysTriggers.contains($0.name) }
    }

    // MARK: looking at the system

    private func locateCrossOver() {
        var found: [CrossOver]
        if settings.crossoverPath.isEmpty {
            found = CrossOver.detectAll()  // nothing picked yet: every bundle in the usual places
        } else {
            found = [settings.crossoverPath].map(CrossOver.init(path:)).filter(\.isValid)
            for path in settings.morePaths ?? [] {
                let more = CrossOver(path: path)
                if more.isValid, !found.contains(more) { found.append(more) }
            }
        }
        crossovers = found
    }

    func refreshFixes() {
        wineserver = fixes?.wineserverConfig()
        audioFix = fixes?.audioIOms()
        chromiumFix = fixes?.chromium() ?? false
        reapplyIfWiped()
    }

    /// First launch on a machine where the shell installer already ran: take its knobs as the settings.
    private func adoptDiskState() {
        guard settings.wanted == nil else { return }
        if let config = wineserver {
            if config.busyCpu > 0 { settings.busyCpu = config.busyCpu * 100 }
            if config.udpService != 0 { settings.udpClass = config.udpService }
            settings.logPath = config.log ?? ""
        }
        if let audioFix { settings.ioMs = (audioFix * 100).rounded() / 100 }
        if crossover != nil { settings.wanted = appliedFixes.map(\.rawValue) }
    }

    func refreshAudio() {
        devices = AudioSystem.devices()
        outputID = AudioSystem.defaultDevice(input: false)
        inputID = AudioSystem.defaultDevice(input: true)
        inputVolume = inputID.flatMap(AudioSystem.inputVolume).map(Double.init)
    }

    private func poll() {
        processQueue.async { [processList] in
            let snapshot = processList.snapshot()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.take(snapshot)
                let on = FunctionKeys.isOn
                if on != self.fkeysOn { self.fkeysOn = on }
                self.evaluateTriggers()
            } }
        }
    }

    /// Ordinary apps come from the workspace, which tells us when one starts or quits: no polling.
    private func refreshApps() {
        let apps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .compactMap { $0.executableURL?.lastPathComponent }.filter { !$0.lowercased().hasPrefix("wine") })
        if apps != appNames { appNames = apps }
    }

    private func take(_ snapshot: [ProcessEntry]) {
        runningNames = Set(snapshot.map(\.name))
        let wine = Set(snapshot.filter(\.isWine).map(\.name))
        let server = !runningNames.isDisjoint(with: CrossOver.serverNames.flatMap { [$0, $0 + ".real"] })
        if wine != wineNames { wineNames = wine }
        if server != wineRunning { wineRunning = server }
        if !server, !pending.isEmpty { pending = [] }
    }

    private func reportStatus() {
        say(.command, "mgf status")
        if !crossovers.isEmpty {
            for crossover in crossovers { say(.ok, "[ OK ] " + L("crossover %@ found", crossover.version ?? "?")) }
            for id in FeatureID.fixes {
                isApplied(id) ? say(.ok, "[ OK ] " + Feature.get(id).title) : say(.output, "[SKIP] " + L("%@: not applied", Feature.get(id).title))
            }
        } else {
            say(.error, "[FAIL] " + L("crossover not found. set the path in settings"))
        }
    }

    // MARK: log and toasts

    func say(_ kind: TermLine.Kind, _ text: String) { log = Array((log + [TermLine(kind: kind, text: text)]).suffix(60)) }

    func toast(_ tone: Tone, _ title: String, _ message: String = "") {
        let toast = Toast(tone: tone, title: title, message: message)
        toasts = Array((toasts + [toast]).suffix(3))
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { [weak self] in self?.toasts.removeAll { $0.id == toast.id } }
    }

    private func fail(_ what: String, _ error: Error) {
        let ns = error as NSError
        // App Management: macos answers EPERM to an app that changes another app without the user's consent
        if ns.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(ns.code) || ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteNoPermissionError {
            say(.error, "[FAIL] \(what): " + L("macos blocked the change"))
            permissionNeeded = !inSetup     // the setup has its own step for this
            return
        }
        say(.error, "[FAIL] \(what): \(error.localizedDescription)")
        toast(.danger, what, error.localizedDescription)
    }

    // MARK: fixes

    /// What to relaunch so the new files load. The patched server starts with the bottle, so restarting
    /// a game is not enough while Steam keeps the bottle alive, and helpers left behind keep it alive too.
    var restartTarget: String {
        if steamWine { return "steam" }
        let games = wineNames.filter { !Self.plumbing.contains($0.lowercased()) }.sorted()
        if !games.isEmpty { return games.prefix(2).joined(separator: ", ") }
        return wineNames.isEmpty ? "crossover" : L("wine (%@ still running)", wineNames.sorted().prefix(2).joined(separator: ", "))
    }
    private var restartNote: String { wineRunning ? L("restart %@ to activate", restartTarget) : "" }

    /// Brings the disk to "exactly these fixes applied", off the main thread: codesign takes a moment.
    private func write(_ want: Set<FeatureID>, touching ids: [FeatureID], then done: @escaping (Error?) -> Void) {
        guard let fixes else { done(FixError.missing("CrossOver.app")); return }
        let config = WineserverConfig(busyCpu: want.contains(.regsave) ? settings.busyCpu / 100 : 0, udpService: want.contains(.wifi) ? settings.udpClass : 0,
                                      log: settings.logPath.isEmpty ? nil : (settings.logPath as NSString).expandingTildeInPath)
        let ioMs = settings.ioMs
        busy = true
        Task.detached {
            let failure: Error? = {
                do {
                    if ids.contains(.regsave) || ids.contains(.wifi) { try config.isIdle ? fixes.uninstallWineserver() : fixes.installWineserver(config) }
                    if ids.contains(.audioBuffer) { try want.contains(.audioBuffer) ? fixes.installAudio(ioMs: ioMs) : fixes.uninstallAudio() }
                    if ids.contains(.chromium) { try want.contains(.chromium) ? fixes.installChromium() : fixes.uninstallChromium() }
                    return nil
                } catch { return error }
            }()
            await MainActor.run {
                self.busy = false
                self.wineserver = fixes.wineserverConfig()
                self.audioFix = fixes.audioIOms()
                self.chromiumFix = fixes.chromium()
                done(failure)
            }
        }
    }

    func setFixes(_ ids: [FeatureID], on: Bool, then done: @escaping (Bool) -> Void = { _ in }) {
        guard live, !ids.isEmpty else { done(false); return }
        var want = Set(appliedFixes)
        if on { want.formUnion(ids) } else { want.subtract(ids) }
        let names = ids.map { Feature.get($0).title }.joined(separator: ", ")
        say(.command, "mgf \(on ? "apply" : "revert") \(ids.map(\.rawValue).joined(separator: " "))")
        write(want, touching: ids) { [self] error in
            if let error { fail(names, error); done(false); return }
            settings.wanted = want.map(\.rawValue).sorted()
            if wineRunning { pending.formUnion(ids) }
            for id in ids { say(.ok, "[ OK ] " + (on ? L("%@: applied", Feature.get(id).title) : L("%@: original restored", Feature.get(id).title))) }
            if wineRunning { say(.warn, "[WARN] " + restartNote) }
            if !inSetup { toast(on ? .success : .info, on ? L("%@ applied", names) : L("%@ removed", names), restartNote) }  // the setup shows its log
            done(true)
        }
    }

    /// CrossOver updates and CXPatcher re-patches replace the patched files. Put back what was wanted, once per launch.
    private func reapplyIfWiped() {
        guard live, !inSetup, !reapplied, !busy, let wanted = settings.wanted else { return }
        let wiped = FeatureID.fixes.filter { wanted.contains($0.rawValue) && !isApplied($0) }
        guard !wiped.isEmpty, crossover != nil else { return }
        reapplied = true
        guard settings.reapply else {  // the user wants to do it by hand: say so, once
            say(.warn, "[WARN] " + L("crossover was updated: the fixes are gone"))
            toast(.warning, L("crossover was updated: the fixes are gone"), L("apply them again from the fixes page"))
            return
        }
        say(.output, "[INFO] " + L("crossover was updated: applying the fixes again"))
        setFixes(wiped, on: true)
    }

    // MARK: function keys

    func setFkeys(_ on: Bool, manual: Bool = true) {
        guard live else { return }
        do {
            try FunctionKeys.set(on)
            fkeysOn = FunctionKeys.isOn
            if manual { auto.manualChange() }
            say(.ok, "[ OK ] " + L("function keys") + ": " + (on ? L("top row sends f1–f12") : L("top row controls brightness and media")) + (manual ? "" : " · " + L("automatic")))
        } catch { fail(L("function keys"), error) }
    }

    func setTriggers(_ names: [String], apps: Bool, gameMode: Bool) {
        settings.fkeysTriggers = names
        settings.fkeysApps = apps
        settings.fkeysGameMode = gameMode
        evaluateTriggers()
    }

    private func evaluateTriggers() {
        guard live else { return }
        let active = (settings.fkeysApps ?? true) && settings.fkeysTriggers.contains(where: runningNames.contains) || (settings.fkeysGameMode && gameModeOn)
        if let want = auto.update(conditionActive: active, isOn: fkeysOn) { setFkeys(want, manual: false) }
    }

    // MARK: audio devices

    func setDevice(_ id: AudioDeviceID, input: Bool) {
        guard live else { return }
        do {
            try AudioSystem.setDefault(id, input: input)
            refreshAudio()
            say(.ok, "[ OK ] " + L("audio devices") + ": " + (input ? L("microphone") : L("output")) + " " + (devices.first { $0.id == id }?.name ?? ""))
        } catch { fail(L("audio devices"), error) }
    }

    func setInputVolume(_ volume: Double) {
        guard live, let inputID else { return }
        inputVolume = volume
        try? AudioSystem.setInputVolume(inputID, Float(volume))
    }

    // MARK: first-run setup

    var inSetup: Bool { settings.setupDone != true }

    func setLanguage(_ code: String) {
        languageBundle = bundle(forLanguage: code)  // before anything reads a string
        settings.language = code
    }

    /// The bundle picked in the setup: from here on the fixes go into this one.
    /// `more`: further bundles that get the same fixes, such as a preview build next to the stable one.
    func useCrossOver(_ path: String, more: [String] = []) {
        settings.crossoverPath = path
        settings.morePaths = more
        locateCrossOver()
        refreshFixes()
        adoptDiskState()
    }

    /// App Management has no API to ask: try, and see what macOS says (CrossOver.isWritable).
    func refreshPermission() {
        // one refusal is enough: every bundle has to take the fixes
        let answers = crossovers.map(\.isWritable)
        let allowed: Bool? = answers.contains(false) ? false : answers.contains(true) ? true : nil
        if allowed != canPatch { canPatch = allowed }
    }

    func openAppManagement() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!)
    }

    func finishSetup(loginItem wantLogin: Bool) {
        setLoginItem(wantLogin)
        settings.setupStep = nil
        settings.setupDone = true
        screen = .fixes
    }

    func restartSetup() {
        settings.setupStep = 0
        settings.setupDone = nil
    }

    private func setLoginItem(_ want: Bool) {
        guard live, want != loginItem else { return }
        do { try want ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch { fail(L("open at login"), error) }
        loginItem = SMAppService.mainApp.status == .enabled
    }

    // MARK: the app's own update

    private var updater: Updater { Updater(repo: String(repoURL.path.dropFirst())) }

    /// One request to GitHub. Finding a release only shows the button: nothing is downloaded until the user asks.
    func checkForUpdate(manual: Bool = false) {
        guard live, updateCheck != .running, !updating else { return }
        updateCheck = .running
        Task {
            do {
                release = try await updater.latest(newerThan: appVersion)
                updateCheck = manual ? .justNow : .atLaunch
            } catch { updateCheck = .failed }
        }
    }

    /// Downloads the release, checks its signature, replaces this app with it and starts the new one.
    func installUpdate() {
        guard live, !updating, !busy, let release else { return }
        let app = Bundle.main.bundleURL, id = Bundle.main.bundleIdentifier ?? ""
        updating = true
        updateFailed = false
        updateLog = [TermLine(kind: .command, text: "mgf update " + release.version)]
        Task {
            do {
                let image = try await updater.download(release)
                updateLog.append(TermLine(kind: .ok, text: "[ OK ] " + L("downloaded %@ · %@", image.lastPathComponent, String(format: "%.1f mb", Double(release.size) / 1e6))))
                updateLog.append(TermLine(kind: .ok, text: "[ OK ] " + L("signed with the mgf release key")))
                try await Task.detached { try Updater.install(image: image, over: app, bundleID: id, version: release.version) }.value
                try? FileManager.default.removeItem(at: image.deletingLastPathComponent())
                updateLog.append(TermLine(kind: .ok, text: "[ OK ] " + L("installed over %@", app.path)))
                updateLog.append(TermLine(kind: .output, text: "[INFO] " + L("restarting")))
                Updater.relaunch(app)
                try? await Task.sleep(for: .milliseconds(700))  // long enough to read the last line
                NSApp.terminate(nil)
            } catch { failUpdate(error) }
        }
    }

    /// The install stopped before the app was replaced: say why, and leave the release page as the way out.
    func failUpdate(_ error: Error) {
        let reason: String
        switch error as? UpdateError {
        case .unsigned: reason = L("the download is not signed with the mgf release key")
        case .foreign: reason = L("the download does not hold this app at that version")
        case .readOnly(let path): reason = L("cannot write to %@", path)
        case nil: reason = error.localizedDescription
        }
        if updateLog.isEmpty, let release { updateLog = [TermLine(kind: .command, text: "mgf update " + release.version)] }
        updateLog.append(TermLine(kind: .error, text: "[FAIL] " + reason))
        updateLog.append(TermLine(kind: .comment, text: "// " + L("nothing was changed. the release page has the same file to install by hand.")))
        updating = false
        updateFailed = true
    }

    func closeUpdateDialog() {
        guard !updating else { return }     // the app is being replaced: there is nothing to go back to
        updateDialog = false
        updateFailed = false
        updateLog = []
    }

    // MARK: settings

    /// nil when the path holds a CrossOver bundle.
    func crossoverProblem(_ path: String) -> String? {
        CrossOver(path: path).isValid ? nil : L("no wineserver under this path. expected a CrossOver.app bundle")
    }

    func apply(_ next: Settings, loginItem wantLogin: Bool) {
        let knobsChanged = next.busyCpu != settings.busyCpu || next.udpClass != settings.udpClass || next.logPath != settings.logPath || next.ioMs != settings.ioMs
        let moved = next.crossoverPath != settings.crossoverPath || (next.morePaths ?? []) != (settings.morePaths ?? [])
        if next.language != settings.language { languageBundle = bundle(forLanguage: next.language) }  // before anything reads a string
        settings = next
        if moved { reapplied = false; locateCrossOver(); refreshFixes() }  // a bundle just added gets the fixes the others have
        setLoginItem(wantLogin)
        say(.ok, "[ OK ] " + L("settings saved"))
        guard live, knobsChanged, !appliedFixes.isEmpty else { toast(.success, L("settings saved")); return }
        // the knobs live inside CrossOver: rewrite the wrapper and the buffer file
        write(Set(appliedFixes), touching: appliedFixes) { [self] error in
            if let error { fail(L("settings"), error); return }
            if wineRunning { pending.formUnion(appliedFixes) }
            toast(.success, L("settings saved"), restartNote)
        }
    }
}
