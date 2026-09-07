import Foundation

enum EditorCandidatePolicy {
    // Exact composer hint visible in the user's screenshot; never match arbitrary history text.
    static func select(placeholders: [String?]) -> Int? {
        let marked = placeholders.indices.filter {
            placeholders[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) == "随心输入"
        }
        if marked.count == 1 { return marked[0] }
        if marked.count > 1 { return nil }
        return placeholders.count == 1 ? 0 : nil
    }
}
