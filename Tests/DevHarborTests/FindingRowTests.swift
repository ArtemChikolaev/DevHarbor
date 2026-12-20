import Testing
@testable import HarborCore
@testable import DevHarbor

private func resource(_ name: String, group: String? = nil, junk: JunkKind? = nil) -> Candidate {
    Candidate(title: name, subtitle: "", icon: "", bytes: 42, risk: .cache,
              operation: .android(name), junk: junk, cacheGroup: group)
}

@Test func toolGroupExpansionPreservesRowIdentity() {
    let group = "VS Code · индексы C++"
    let indexes = (0..<1000).map { resource("index-\($0)", group: group) }
    let items = indexes + [resource("dart", group: "Dart")]
    func rows(_ folded: Bool) -> [FindingRow] {
        FindingRow.rows(for: items, page: .tools, expanded: [], cacheGroups: [],
                        foldedTools: folded ? [group] : [])
    }
    let collapsed = rows(true).map(\.id)
    let expanded = rows(false).map(\.id)
    #expect(collapsed == ["tool:" + group, "tool:Dart", "item:avd:dart"])
    #expect(expanded.count == 1003)
    #expect(Set(expanded).count == expanded.count)
    #expect(expanded.filter { collapsed.contains($0) } == collapsed)
    #expect(rows(true).map(\.id) == collapsed)
}

@Test func equalSizedGroupsHaveStableOrderAndOnlyVisibleMembers() {
    let a = resource("one", group: "A", junk: .logs)
    let b = resource("two", group: "B", junk: .caches)
    func ids(_ items: [Candidate], _ page: Page) -> [String] {
        FindingRow.rows(for: items, page: page, expanded: [.logs], cacheGroups: ["B"],
                        foldedTools: []).map(\.id)
    }
    for page in [Page.tools, .caches, .junk] {
        #expect(ids([b, a], page) == ids([a, b], page))
    }
    #expect(ids([a, b], .caches) == ["cache:A", "cache:B", "item:avd:two"])
    #expect(ids([a, b], .junk).filter { $0.hasPrefix("item:") } == ["item:avd:one"])
    #expect(ids([b], .tools) == ["tool:B", "item:avd:two"])
    #expect(ids([resource("single")], .caches) == ["item:avd:single"])
    #expect(ids([b, a], .applications) == ["item:avd:two", "item:avd:one"])
}
