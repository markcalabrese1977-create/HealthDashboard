import Foundation

// App-target only. A marker written at the start of every background run and removed when the run
// finishes, so a run that was killed (or frozen) before it could log shows up in the refreshDurations dump
// as "started, never finished". Compiled in every configuration so the call sites need no #if; the writes
// and the dump are DEBUG-only, like RefreshDurationLog.

nonisolated struct RefreshRunMarker: Codable, Equatable {
    var id: String
    var source: String
    var start: Date
    var appState: String
    var protectedData: Bool
}

nonisolated enum RunMarkers {
    static let key = "debug.refreshRunMarkers.v1"
    static let capacity = 20
    /// Markers older than this are dropped on the next write (a finished or long-dead run).
    static let maxAge: TimeInterval = 7 * 24 * 3600
    /// A marker younger than this may simply be a run in progress.
    static let unfinishedMinAge: TimeInterval = 60

    /// begin/finish are a load-modify-save of one array, and observer callbacks (a leader and its joiners) call
    /// them concurrently from detached tasks. Without this lock a begin that loaded before a finish saved writes
    /// the finished marker back, which the dump then reports as "started, never finished".
    private static let lock = NSLock()

    private static var shared: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    /// Writes the marker synchronously (before any HealthKit work) and returns its id. nil in Release.
    @discardableResult
    static func begin(source: String, state: AppStateSnapshot, now: Date = Date(),
                      defaults: UserDefaults? = nil) -> String? {
        #if DEBUG
        let id = UUID().uuidString
        lock.lock(); defer { lock.unlock() }
        var all = load(defaults: defaults).filter { now.timeIntervalSince($0.start) < maxAge }
        all.append(RefreshRunMarker(id: id, source: source, start: now,
                                    appState: state.appState, protectedData: state.protectedDataAvailable))
        if all.count > capacity { all.removeFirst(all.count - capacity) }
        save(all, defaults: defaults)
        return id
        #else
        return nil
        #endif
    }

    /// Removes the marker. Safe to call with nil, twice, or for an unknown id.
    static func finish(_ id: String?, defaults: UserDefaults? = nil) {
        #if DEBUG
        guard let id else { return }
        lock.lock(); defer { lock.unlock() }
        let all = load(defaults: defaults)
        guard all.contains(where: { $0.id == id }) else { return }
        save(all.filter { $0.id != id }, defaults: defaults)
        #endif
    }

    static func load(defaults: UserDefaults? = nil) -> [RefreshRunMarker] {
        guard let data = (defaults ?? shared)?.data(forKey: key),
              let all = try? JSONDecoder().decode([RefreshRunMarker].self, from: data) else { return [] }
        return all
    }

    private static func save(_ all: [RefreshRunMarker], defaults: UserDefaults?) {
        if let data = try? JSONEncoder().encode(all) { (defaults ?? shared)?.set(data, forKey: key) }
    }

    /// Markers with no matching finish, old enough that they are not just a run in progress.
    static func unfinished(now: Date = Date(), minAge: TimeInterval = unfinishedMinAge,
                           defaults: UserDefaults? = nil) -> [RefreshRunMarker] {
        load(defaults: defaults).filter { now.timeIntervalSince($0.start) >= minAge }
    }

    static func line(_ m: RefreshRunMarker, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "  ⏱ started, never finished: source=\(m.source) at=\(f.string(from: m.start))"
            + " age=\(Int(now.timeIntervalSince(m.start))) s appState=\(m.appState) protectedData=\(m.protectedData)"
    }
}
