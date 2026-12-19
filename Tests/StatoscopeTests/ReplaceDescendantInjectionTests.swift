import XCTest
@_spi(SCT) import Statoscope

// PARITY_AUDIT.md Issue 21 (Kotlin: ReplaceDescendantInjectionTest): a root that replaces a grandchild by
// writing through the middle level (`state.mid?.leaf = ...`) keeps the middle store: its injections, running
// effects and state stay, its defaultTrigger doesn't fire again, and only the grandchild is replaced.
struct RDIStamp: Injectable, Equatable {
    static var defaultValue: RDIStamp { RDIStamp(label: "missing") }
    var label: String
}

struct RDINeverEndingEffect: Effect {
    func runEffect() async throws -> RDINested.Mid.When {
        try await Task.sleep(nanoseconds: 10_000_000_000)
        return .bump
    }
}

enum RDINested {
    @Reducer struct Leaf {
        struct State { var label: String = ""; var triggered: Int = 0 }
        enum When { case started }
        static var defaultTrigger: When? { .started }
        static func update(_ when: When, state: inout State, effectsState: inout EffectsState<When>, dependencies: ReducerDependencies) throws {
            state.triggered += 1
        }
    }
    @Reducer struct Mid {
        struct State { var value: Int = 0; var triggered: Int = 0; var readStamp: String = ""; @SubState var leaf: Leaf.State? }
        enum When { case started, inject(String), read, bump, startEffect }
        static var defaultTrigger: When? { .started }
        static func update(_ when: When, state: inout State, effectsState: inout EffectsState<When>, dependencies: ReducerDependencies) throws {
            switch when {
            case .started: state.triggered += 1
            case .inject(let s): dependencies.inject(RDIStamp(label: s))
            case .read:
                let stamp: RDIStamp? = try? dependencies.resolve()
                state.readStamp = stamp?.label ?? "missing"
            case .bump: state.value += 1
            case .startEffect: effectsState.enqueue(RDINeverEndingEffect())
            }
        }
    }
    @Reducer struct Root {
        struct State { @SubState var mid: Mid.State? }
        enum When { case create, replaceLeafThroughMid, removeLeafThroughMid, assignFreshMidWithLeaf }
        static func update(_ when: When, state: inout State, effectsState: inout EffectsState<When>, dependencies: ReducerDependencies) throws {
            switch when {
            case .create:
                var m = Mid.State(); m.leaf = Leaf.State(label: "a"); state.mid = m
            case .replaceLeafThroughMid:
                state.mid?.leaf = Leaf.State(label: "b")
            case .removeLeafThroughMid:
                state.mid?.leaf = nil
            case .assignFreshMidWithLeaf:
                state.mid = Mid.State(leaf: SubState(wrappedValue: Leaf.State(label: "b")))
            }
        }
    }
}

final class ReplaceDescendantInjectionTests: XCTestCase {

    private func rootWithInjectedMiddle() -> (RDINested.Root.Store, RDINested.Mid.Store) {
        let root = RDINested.Root.Store(initialState: .init())
        root.send(.create)
        let mid = root.children.mid!
        mid.send(.bump)
        mid.send(.inject("injected"))
        mid.send(.read)
        XCTAssertEqual(mid.state.readStamp, "injected", "sanity: the injection resolves before the replacement")
        return (root, mid)
    }

    func testReplacingALeafThroughTheMiddleKeepsTheMiddleAndItsInjection() {
        let (root, mid1) = rootWithInjectedMiddle()
        let leaf1 = mid1.children.leaf!

        root.send(.replaceLeafThroughMid)
        let mid2 = root.children.mid!
        mid2.send(.read)

        XCTAssertTrue(mid1 === mid2, "the middle store is kept")
        XCTAssertEqual(mid2.state.value, 1, "its own state is untouched")
        XCTAssertEqual(mid2.state.triggered, 1, "its defaultTrigger doesn't fire again")
        XCTAssertEqual(mid2.state.readStamp, "injected", "what it injected survives")
        let leaf2 = mid2.children.leaf!
        XCTAssertFalse(leaf1 === leaf2, "the leaf written to is a new store")
        XCTAssertEqual(leaf2.state.label, "b", "with the new value")
        XCTAssertEqual(leaf2.state.triggered, 1, "and its defaultTrigger fired")
        XCTAssertEqual(root.state.mid?.leaf?.label, "b", "and the root sees it")
    }

    func testReplacingALeafThroughTheMiddleKeepsTheMiddlesRunningEffects() {
        let (root, mid) = rootWithInjectedMiddle()
        mid.send(.startEffect)

        root.send(.replaceLeafThroughMid)

        XCTAssertTrue(root.children.mid === mid)
        XCTAssertEqual(mid.effects.count, 1, "the middle's effect is still there")
    }

    func testRemovingALeafThroughTheMiddleRecreatesTheMiddle() {
        let (root, mid1) = rootWithInjectedMiddle()

        root.send(.removeLeafThroughMid)
        let mid2 = root.children.mid!

        XCTAssertFalse(mid1 === mid2, "a child taken to nil is a reset, as in statoscope-kotlin: the middle is recreated, as before")
        XCTAssertNil(mid2.children.leaf)
    }

    func testAssigningAFreshMiddleWithALeafRecreatesTheMiddle() {
        let (root, mid1) = rootWithInjectedMiddle()

        root.send(.assignFreshMidWithLeaf)
        let mid2 = root.children.mid!
        mid2.send(.read)

        XCTAssertFalse(mid1 === mid2, "a value built with an initializer is a reassignment, not a write-through")
        XCTAssertEqual(mid2.state.readStamp, "missing", "so what the old store injected is lost")
    }
}
