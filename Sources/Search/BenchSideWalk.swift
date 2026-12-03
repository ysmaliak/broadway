import AppKit

@MainActor
enum BenchSideWalk {
    static func run(_ request: [String: Any], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        guard Store.testing else { answer(["error": "sidewalk is for test runs"]); return }
        guard let content = browser.window?.contentView,
              let page = content.kitSubviews(of: SidePageView.self).first(where: { $0.preview == nil && !$0.embedded && !$0.isHiddenOrHasHiddenAncestor })
        else { answer(["error": "no side page"]); return }
        content.layoutSubtreeIfNeeded()
        var visited = Set<ObjectIdentifier>()
        var buttons: [(label: String, node: NSObject)] = []
        func walk(_ node: Any, depth: Int) {
            guard depth < 40, let node = node as? NSObject, visited.insert(ObjectIdentifier(node)).inserted else { return }
            let element = node as? NSAccessibilityProtocol
            if let element, element.isAccessibilityElement(), element.accessibilityRole() == .button,
               let label = element.accessibilityLabel(), !label.isEmpty {
                buttons.append((label, node))
            }
            for child in element?.accessibilityChildren() ?? [] { walk(child, depth: depth + 1) }
        }
        walk(page, depth: 0)
        var served = 0
        var told = Set<ObjectIdentifier>()
        func serve(_ node: Any, depth: Int) {
            guard depth < 12, let node = node as? NSObject, told.insert(ObjectIdentifier(node)).inserted else { return }
            if node is SideRowStandIn || node is TabRowView { served += 1 }
            let ask = NSSelectorFromString("accessibilityAttributeValue:")
            guard node.responds(to: ask), let children = node.perform(ask, with: "AXChildren")?.takeUnretainedValue() as? [Any] else { return }
            for child in children { serve(child, depth: depth + 1) }
        }
        if let scroll = page.kitSubviews(of: SideScrollView.self).first { serve(scroll, depth: 0) }
        let rows = page.kitSubviews(of: TabRowView.self)
        var out: [String: Any] = ["labels": buttons.map(\.label), "served": served,
                                  "built": rows.filter { $0.tab != nil && !$0.isHiddenOrHasHiddenAncestor }.count,
                                  "pooled": rows.filter(\.pooled).count]
        if let wanted = request["press"] as? String {
            guard let hit = buttons.first(where: { $0.label == wanted }) else { answer(["error": "no button " + wanted]); return }
            out["pressed"] = (hit.node as? NSAccessibilityProtocol)?.accessibilityPerformPress() ?? false
            out["standIn"] = hit.node is SideRowStandIn
            out["active"] = browser.active?.label ?? ""
        }
        answer(out)
    }
}
