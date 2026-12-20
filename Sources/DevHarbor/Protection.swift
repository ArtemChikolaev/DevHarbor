import HarborCore
import SwiftUI

extension Model {
    func readRules() {
        do {
            rules = try journal.exclusions()
            policy = ExclusionPolicy(rules)
            rulesError = nil
        } catch { rulesError = error.localizedDescription }
        invalidateRulesCache()
        if cacheSummary != nil { updateSummary() }
    }

    func changeRule(_ rule: Exclusion, remove: Bool = false) {
        guard !changing, rulesError == nil else { return }
        var next = rules.filter { $0 != rule }
        if !remove { next.append(rule) }
        do { try journal.saveExclusions(next, replacing: rules) }
        catch { message = error.localizedDescription }
        selected = []
        readRules()
    }

    func protectedItems(_ items: [Candidate], app: Application? = nil) -> [Candidate] {
        guard !rules.isEmpty || rulesError != nil else { return items }
        return items.map { item in
            var value = item
            if rulesError != nil { value.blockedReason = "Нет правил" }
            else if policy.excludes(item, app: app) { value.blockedReason = "Исключено" }
            return value
        }
    }
}
