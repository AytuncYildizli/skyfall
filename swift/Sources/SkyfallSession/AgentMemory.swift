import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// AgentMemory — what Skyfall knows of one agent while it is connected
//
// The controls it was shown, by the ids it uses for them, the app it is
// working in, and the apps the person allowed it. All of it is gone when the
// agent disconnects.
// ---------------------------------------------------------------------------

final class AgentMemory: @unchecked Sendable {
    struct Place: Equatable, Sendable {
        var pid: Int32
        var app: String
    }

    struct Control: Sendable {
        var element: Element
        var place: Place
        fileprivate var key: String
        fileprivate var look: Int
    }

    private let lock = NSLock()
    private var controls: [String: Control] = [:]
    private var idsByKey: [String: [String]] = [:]
    private var lastId = 0
    private var look = 0
    private var allowed: Set<String> = []
    private var isConnected = false
    private var steps: [String] = []
    private var currentPlace: Place?
    private let limit: Int

    init(limit: Int = 6000) { self.limit = limit }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The app the agent last looked at, opened or was told is in front: the
    /// one it means by a key or a scroll.
    var place: Place? {
        get { withLock { currentPlace } }
        set { withLock { currentPlace = newValue } }
    }

    var connected: Bool {
        get { withLock { isConnected } }
        set { withLock { isConnected = newValue } }
    }

    /// The last things the agent did, oldest first.
    var earlier: [String] { withLock { steps } }

    func note(_ step: String) {
        withLock { if steps.last != step { steps = (steps + [step]).suffix(4) } }
    }

    func allows(_ app: String) -> Bool { withLock { allowed.contains(app) } }

    /// Holds until the agent disconnects, so not for one that never connected.
    func allow(_ app: String) {
        withLock { if isConnected { _ = allowed.insert(app) } }
    }

    /// Before the controls of a window are named. Old ones go when there are
    /// too many.
    func beginLook() {
        withLock {
            if controls.count > limit {
                for (id, control) in controls where control.look < look {
                    controls[id] = nil
                    idsByKey[control.key]?.removeAll { $0 == id }
                    if idsByKey[control.key]?.isEmpty == true { idsByKey[control.key] = nil }
                }
            }
            look += 1
        }
    }

    /// The id of a control: the one it had before, or a new one. An id is
    /// never given to another control.
    func id(of element: Element, in place: Place) -> String {
        // A field without a name is called by what is in it, which changes.
        let name = element.ref != nil && fieldRoles.contains(element.role) ? "" : element.label
        var key = "\(place.pid)|\(element.role)|\((element.menu ?? []).joined(separator: "|"))|\(name)"
        if let ref = element.ref, element.menu == nil {
            key += "|\(CFHash(ref.element))"
        } else {
            key += "|\(element.x),\(element.y),\(element.width),\(element.height)"
        }
        return withLock {
            let known = idsByKey[key]?.first { id in
                guard let old = controls[id]?.element.ref, let new = element.ref, element.menu == nil else { return true }
                return old.isSame(as: new)
            }
            let id = known ?? {
                lastId += 1
                idsByKey[key, default: []].append("e\(lastId)")
                return "e\(lastId)"
            }()
            controls[id] = Control(element: element, place: place, key: key, look: look)
            return id
        }
    }

    func control(_ id: String) -> Control? { withLock { controls[id] } }
}

/// One memory for each agent, by the session its calls carry.
final class AgentMemories: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String: AgentMemory] = [:]

    func memory(of session: String?) -> AgentMemory {
        lock.lock()
        defer { lock.unlock() }
        let session = session ?? ""
        if let known = all[session] { return known }
        // Callers that never connected do not pile up.
        let strangers = all.filter { !$0.value.connected }
        if strangers.count >= 8 { strangers.keys.forEach { all[$0] = nil } }
        let new = AgentMemory()
        all[session] = new
        return new
    }

    func forget(_ session: String?, _ memory: AgentMemory) {
        lock.lock()
        defer { lock.unlock() }
        memory.connected = false
        if all[session ?? ""] === memory { all[session ?? ""] = nil }
    }
}
