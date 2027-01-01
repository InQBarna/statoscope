import XCTest
@_spi(SCT) import Statoscope

// PARITY_AUDIT.md Issue 20 (Kotlin: ThrowingUpdateTest): an update() that throws commits nothing — not the
// state it changed, not the children it assigned, not the effects it enqueued or cancelled. What it injected
// stays, on both platforms.
struct TUError: Error {}

struct TUNeverEndingEffect: Effect, Equatable {
    func runEffect() async throws -> TUThrowing.Parent.When {
        try await Task.sleep(nanoseconds: 10_000_000_000)
        return .noop
    }
}

struct TUStamp: Injectable {
    static var defaultValue: TUStamp { TUStamp(label: "missing") }
    var label: String
}

enum TUThrowing {
    @Reducer struct Child {
        struct State { var triggered: Int = 0 }
        enum When { case started }
        static var defaultTrigger: When? { .started }
        static func update(_ when: When, state: inout State, effectsState: inout EffectsState<When>, dependencies: ReducerDependencies) throws {
            state.triggered += 1
        }
    }
    @Reducer struct Parent {
        struct State {
            var value: Int = 0
            var readStamp: String = ""
            @SubState var child: Child.State?
        }
        enum When { case mutateThenThrow, enqueueThenThrow, startEffect, cancelThenThrow, injectThenThrow, read, bump, noop }
        static func update(_ when: When, state: inout State, effectsState: inout EffectsState<When>, dependencies: ReducerDependencies) throws {
            switch when {
            case .mutateThenThrow:
                state.value = 42
                state.child = Child.State()
                throw TUError()
            case .enqueueThenThrow:
                effectsState.enqueue(TUNeverEndingEffect())
                throw TUError()
            case .startEffect:
                effectsState.enqueue(TUNeverEndingEffect())
            case .cancelThenThrow:
                effectsState.cancelAllEffects()
                throw TUError()
            case .injectThenThrow:
                dependencies.inject(TUStamp(label: "injected"))
                throw TUError()
            case .read:
                let stamp: TUStamp? = try? dependencies.resolve()
                state.readStamp = stamp?.label ?? "missing"
            case .bump:
                state.value += 1
            case .noop:
                break
            }
        }
    }
}

final class ThrowingUpdateTests: XCTestCase {

    func testAThrowingUpdateCommitsNoStateNorChildren() {
        let store = TUThrowing.Parent.Store(initialState: .init())

        store.send(.mutateThenThrow)

        XCTAssertEqual(store.state.value, 0, "the state it changed is discarded")
        XCTAssertNil(store.state.child)
        XCTAssertNil(store.children.child, "the child it assigned is never created")
    }

    func testAThrowingUpdateLaunchesNoneOfTheEffectsItEnqueued() {
        let store = TUThrowing.Parent.Store(initialState: .init())

        store.send(.enqueueThenThrow)
        XCTAssertTrue(store.effects.isEmpty, "what it enqueued is discarded")

        store.send(.bump)
        XCTAssertEqual(store.state.value, 1, "the next event is processed as usual")
        XCTAssertTrue(store.effects.isEmpty, "and doesn't launch the discarded effect")
    }

    func testAThrowingUpdateDoesntCancelTheRunningEffects() {
        let store = TUThrowing.Parent.Store(initialState: .init())
        store.send(.startEffect)
        XCTAssertEqual(store.effects.count, 1)

        store.send(.cancelThenThrow)

        XCTAssertEqual(store.effects.count, 1, "the running effect is kept")
        store.send(.bump)
        XCTAssertEqual(store.effects.count, 1)
        XCTAssertEqual(store.state.value, 1)
    }

    func testWhatAThrowingUpdateInjectedStays() {
        let store = TUThrowing.Parent.Store(initialState: .init())

        store.send(.injectThenThrow)
        store.send(.read)

        XCTAssertEqual(store.state.readStamp, "injected", "an injection is not part of the state: it is not undone (same in statoscope-kotlin)")
    }
}
