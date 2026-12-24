import Foundation
import Testing
import TestSupport

@Suite(.serialized)
struct TestDefaultsTests {
    /// Own names: leases of other tests running at the same moment do not change which name is free here.
    private let prefix = "shared-ios-test-pool-self"

    @Test func simultaneousLeasesHaveDifferentNames() {
        let first = TestDefaults.make(prefix: prefix)
        let second = TestDefaults.make(prefix: prefix)
        #expect(TestDefaults.domain(of: first) != TestDefaults.domain(of: second))
    }

    @Test func releasedLeaseIsWipedAndReused() {
        var first: UserDefaults? = TestDefaults.make(prefix: prefix)
        let name = TestDefaults.domain(of: first!)
        first!.set("old", forKey: "value")
        first = nil

        let next = TestDefaults.make(prefix: prefix)
        #expect(TestDefaults.domain(of: next) == name)
        #expect(next.object(forKey: "value") == nil)
    }

    @Test func sequentialLeasesReuseAHandfulOfNames() {
        var names: Set<String> = []
        for value in 0..<50 {
            let defaults = TestDefaults.make(prefix: prefix)
            names.insert(TestDefaults.domain(of: defaults))
            defaults.set(value, forKey: "value")
        }
        #expect(names.count <= 5)
    }
}
