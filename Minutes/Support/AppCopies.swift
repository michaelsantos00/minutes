import AppKit
import os

/// Other installed copies of Minutes, so an old one doesn't keep starting
/// after an update. On 2026-12-12 the disk image had put 0.2.0 in
/// /Applications while 0.1.0 (from `scripts/install.sh`) stayed in
/// ~/Applications, and Spotlight and the Dock kept opening the old one, so
/// meetings in a Synology Drive folder still couldn't be deleted (fixed in
/// 0.2.0). At launch Minutes offers to open a newer copy, or to move an older
/// (or equal) one to the Trash and point the agent apps that started it here.
enum AppCopies {
    struct Copy {
        let url: URL
        let bundleID: String
        let version: String
        let build: Int
        let executable: URL

        init?(at url: URL, bundleID: String) {
            let info = url.appendingPathComponent("Contents/Info.plist")
            guard let plist = NSDictionary(contentsOf: info) as? [String: Any],
                  plist["CFBundleIdentifier"] as? String == bundleID,
                  let name = plist["CFBundleExecutable"] as? String else { return nil }
            self.url = url.standardizedFileURL
            self.bundleID = bundleID
            version = plist["CFBundleShortVersionString"] as? String ?? "?"
            build = Int(plist["CFBundleVersion"] as? String ?? "") ?? 0
            executable = self.url.appendingPathComponent("Contents/MacOS/\(name)")
        }

        /// By build number, then by version ("0.2.10" after "0.2.9").
        func isNewer(than other: Copy) -> Bool {
            if build != other.build { return build > other.build }
            return version.compare(other.version, options: .numeric) == .orderedDescending
        }

        /// The folder it's in, for people: "/Applications", "~/Applications".
        var place: String {
            let folder = url.deletingLastPathComponent().path
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
        }

        /// Kept after "Keep Both": that copy at that version isn't asked about again.
        var keepKey: String { "\(url.path)|\(version)|\(build)" }
    }

    private static let log = Logger(subsystem: "com.devenio.Minutes", category: "copies")

    /// Where a copy counts as installed. Builds in DerivedData, a mounted disk
    /// image or the Trash don't.
    static func folders(home: URL) -> [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true),
         home.appendingPathComponent("Applications", isDirectory: true)]
    }

    static func isInstalled(_ url: URL, folders: [URL]) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        guard !path.contains("/.Trash/") else { return false }
        return folders.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    /// Other installed copies of `current`: under its name in each folder, and
    /// wherever Launch Services knows one (`known`).
    static func others(than current: Copy, folders: [URL], known: [URL] = []) -> [Copy] {
        var seen: Set<String> = [current.url.resolvingSymlinksInPath().path]
        var found: [Copy] = []
        let named = folders.map { $0.appendingPathComponent(current.url.lastPathComponent, isDirectory: true) }
        for url in named + known {
            let path = url.resolvingSymlinksInPath().path
            guard !seen.contains(path), isInstalled(url, folders: folders),
                  let copy = Copy(at: url, bundleID: current.bundleID) else { continue }
            seen.insert(path)
            found.append(copy)
        }
        return found
    }

    /// Asks about another installed copy, once the app is up.
    @MainActor static func checkAtLaunch() {
        guard let bundleID = Bundle.main.bundleIdentifier,
              let current = Copy(at: Bundle.main.bundleURL, bundleID: bundleID) else { return }
        let folders = folders(home: FileManager.default.homeDirectoryForCurrentUser)
        // Only an installed copy asks, not a build run from Xcode or the disk image.
        guard isInstalled(current.url, folders: folders) else { return }
        let kept = Set(UserDefaults.standard.stringArray(forKey: AppSettings.Key.keptAppCopies) ?? [])
        let others = others(than: current, folders: folders,
                            known: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID))
            .filter { !kept.contains($0.keepKey) }
        guard !others.isEmpty else { return }
        log.info("Other copies of Minutes: \(others.map { "\($0.url.path) \($0.version)" }.joined(separator: ", "), privacy: .public)")
        if let newer = others.filter({ $0.isNewer(than: current) }).max(by: { $1.isNewer(than: $0) }) {
            offerToOpen(newer, insteadOf: current)
        } else if let other = others.first {
            offerToRemove(other, keeping: current)
        }
    }

    // MARK: A newer copy

    @MainActor private static func offerToOpen(_ newer: Copy, insteadOf current: Copy) {
        let alert = NSAlert()
        alert.messageText = "Open Minutes \(newer.version)?"
        alert.informativeText = "This is an older copy of Minutes (\(current.version)) in \(current.place). "
            + "Minutes \(newer.version) is installed in \(newer.place), and it can move this copy to the Trash."
        alert.addButton(withTitle: "Open Minutes \(newer.version)")
        alert.addButton(withTitle: "Keep Using This Copy")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            keep(newer)
            return
        }
        // Open it once this copy has quit, so it doesn't find this one running.
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        opener.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\"",
                            "sh", String(getpid()), newer.url.path]
        do {
            try opener.run()
        } catch {
            log.error("Couldn't open the newer copy after quitting: \(error.localizedDescription, privacy: .public)")
            NSWorkspace.shared.activateFileViewerSelecting([newer.url])
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: An older (or the same) copy

    @MainActor private static func offerToRemove(_ other: Copy, keeping current: Copy) {
        let running = runningApps(at: other)
        let alert = NSAlert()
        alert.messageText = "Move the Other Copy of Minutes to the Trash?"
        var text = "Minutes \(other.version) is also installed in \(other.place). Spotlight, the Dock or Open at Login "
            + "can start it instead of this copy (\(current.version), in \(current.place))."
        if !running.isEmpty {
            text += "\n\nIt’s open now, so Minutes quits it first. If it’s recording, the recording stops and is saved."
        }
        alert.informativeText = text
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Keep Both")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            keep(other)
            return
        }
        Task { await remove(other, quitting: running) }
    }

    @MainActor private static func runningApps(at copy: Copy) -> [NSRunningApplication] {
        let path = copy.url.resolvingSymlinksInPath().path
        return NSRunningApplication.runningApplications(withBundleIdentifier: copy.bundleID).filter {
            // `Minutes --mcp` (an agent's server) isn't an app that can quit; it keeps running from the Trash.
            $0.processIdentifier != getpid() && $0.activationPolicy != .prohibited
                && $0.bundleURL?.resolvingSymlinksInPath().path == path
        }
    }

    @MainActor private static func remove(_ other: Copy, quitting running: [NSRunningApplication]) async {
        for app in running { app.terminate() }
        // A recording is stopped and saved first, which takes a moment.
        let deadline = Date().addingTimeInterval(30)
        while running.contains(where: { !$0.isTerminated }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard running.allSatisfy(\.isTerminated) else {
            tell("Minutes \(other.version) Is Still Open",
                 "It didn’t quit, so it’s still in \(other.place). Quit it, then open this copy again.", showing: other.url)
            return
        }
        do {
            try FileManager.default.trashItem(at: other.url, resultingItemURL: nil)
        } catch {
            tell("Couldn’t Move Minutes \(other.version) to the Trash",
                 "\(error.localizedDescription) Remove it from \(other.place) in Finder.", showing: other.url)
            return
        }
        log.info("Moved \(other.url.path, privacy: .public) (\(other.version, privacy: .public)) to the Trash")

        // Open at Login may have been turned on from the other copy.
        if LoginItem.isEnabled { _ = LoginItem.set(true) }
        let agents = AgentSetup.repoint(from: other.executable.path)
        if !agents.updated.isEmpty {
            log.info("Pointed \(agents.updated.map(\.title).joined(separator: ", "), privacy: .public) at this copy")
        }
        if !agents.manual.isEmpty {
            let names = ListFormatter.localizedString(byJoining: agents.manual.map(\.title))
            tell("Moved Minutes \(other.version) to the Trash",
                 "\(names) still \(agents.manual.count == 1 ? "starts" : "start") that copy for Minutes’ meetings. "
                 + "Connect \(agents.manual.count == 1 ? "it" : "them") again in Settings › AI Agents.", showing: nil)
        }
    }

    @MainActor private static func keep(_ copy: Copy) {
        let d = UserDefaults.standard
        let kept = d.stringArray(forKey: AppSettings.Key.keptAppCopies) ?? []
        if !kept.contains(copy.keepKey) { d.set(kept + [copy.keepKey], forKey: AppSettings.Key.keptAppCopies) }
    }

    @MainActor private static func tell(_ title: String, _ message: String, showing url: URL?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if url != nil { alert.addButton(withTitle: "Show in Finder") }
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn, let url {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
