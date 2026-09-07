import Foundation
@main struct PolicyTest {
    static func main() {
        precondition(EditorCandidatePolicy.select(placeholders: []) == nil)
        precondition(EditorCandidatePolicy.select(placeholders: [nil]) == 0)
        precondition(EditorCandidatePolicy.select(placeholders: [nil, nil]) == nil)
        precondition(EditorCandidatePolicy.select(placeholders: ["搜索", "随心输入"]) == 1)
        precondition(EditorCandidatePolicy.select(placeholders: ["随心输入", "随心输入"]) == nil)
        precondition(EditorCandidatePolicy.select(placeholders: ["历史提到随心输入", nil]) == nil)
        print("PASS 6 candidate selection cases")
    }
}
