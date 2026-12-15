import Combine
import XCTest

final class ChangedValueAssignmentTests: XCTestCase {
    private final class Holder: ObservableObject {
        @Published var days: Set<Int> = []
    }

    func testOnlyADifferentValueIsPublished() {
        let holder = Holder()
        var publications = 0
        let watching = holder.objectWillChange.sink { publications += 1 }
        let source = PassthroughSubject<Set<Int>, Never>()
        let assigning = source.assignChanges(to: \.days, on: holder)

        source.send([])
        XCTAssertEqual(publications, 0)
        source.send([1])
        source.send([1])
        source.send([2, 1])
        source.send([1, 2])

        XCTAssertEqual(publications, 2)
        XCTAssertEqual(holder.days, [1, 2])
        withExtendedLifetime((watching, assigning)) {}
    }

    func testTheHolderIsNotKeptAlive() {
        weak var released: Holder?
        let source = PassthroughSubject<Set<Int>, Never>()
        var assigning: AnyCancellable?
        do {
            let holder = Holder()
            released = holder
            assigning = source.assignChanges(to: \.days, on: holder)
        }

        XCTAssertNil(released)
        source.send([1])
        withExtendedLifetime(assigning) {}
    }
}
