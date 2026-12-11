import Testing

@testable import Domain

@Suite("Ranking rule registry")
struct RankingRuleRegistryTests {
    @Test("Every configurable signal except time dynamics has exactly one rule, and every rule has a definition")
    func everyDefinedSignalHasOneRule() {
        let ruleIDs = RankingRule.all.map(\.id)
        #expect(Set(ruleIDs).count == ruleIDs.count, "duplicate rules")
        let definedIDs = Set(RankingPolicy.allSignals.map(\.id)).subtracting([.timeAdjustment])
        #expect(Set(ruleIDs) == definedIDs)
    }

    @Test("Signal rules score as signals and modifier rules as modifiers")
    func rulesMatchTheirDefinitionCategory() {
        for rule in RankingRule.signals {
            #expect(rule.id.definition?.category != .modifier, "\(rule.id.rawValue)")
        }
        for rule in RankingRule.modifiers {
            #expect(rule.id.definition?.category == .modifier, "\(rule.id.rawValue)")
        }
    }

    @Test("A rule's suppressors run before it, so suppression never depends on evaluation order")
    func suppressorsRunEarlier() {
        var earlierIDs: Set<RankingSignalID> = []
        for rule in RankingRule.all {
            #expect(rule.suppressedBy.isSubset(of: earlierIDs), "\(rule.id.rawValue) is suppressed by a later rule")
            earlierIDs.insert(rule.id)
        }
    }
}
