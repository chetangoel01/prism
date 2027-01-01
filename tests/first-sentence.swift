import Foundation

/// Checks the heroes' first sentence (firstSentence in Sources/Models.swift) on made-up overviews, on a Mac, where the
/// system's sentences end after "Lt." too. The function is copied out of Models.swift, which needs the whole app:
///   sed -n '/^\/\/\/ An overview.s first sentence/,/^}/p' Sources/Models.swift > /tmp/first.swift && \
///   xcrun swiftc -swift-version 6 -default-isolation MainActor -parse-as-library /tmp/first.swift \
///       tests/first-sentence.swift -o /tmp/first-sentence && /tmp/first-sentence
@main struct FirstSentenceTest {
    static func main() {
        let cases: [(String, String)] = [
            ("A quiet town hides a secret. Nobody talks about it.", "A quiet town hides a secret."),
            ("Lt. Henri Vasseur, an officer cut off from his company, finds a castle. Inside, a baron waits.",
             "Lt. Henri Vasseur, an officer cut off from his company, finds a castle."),
            ("Dr. Rivera and Mrs. Okafor open a clinic. It fails.", "Dr. Rivera and Mrs. Okafor open a clinic."),
            ("An engineer in the U.S. Army builds a base under the ice. It works.",
             "An engineer in the U.S. Army builds a base under the ice."),
            ("J. Arthur Penn takes the case. He loses.", "J. Arthur Penn takes the case."),
            ("\"Sgt. Moss is late,\" she says. He is.", "\"Sgt. Moss is late,\" she says."),
            ("One line and no full stop", "One line and no full stop"),
            ("  Spaces around it.  Then more.", "Spaces around it."),
            ("Who did it? Nobody knows.", "Who did it?"),
            ("He ends in Rome. The end.", "He ends in Rome."),
            ("", ""),
        ]
        var failed = 0
        for (text, wanted) in cases {
            let got = firstSentence(text)
            if got != wanted { failed += 1 }
            print("\(got == wanted ? "PASS" : "FAIL") \(text.debugDescription) -> \(got.debugDescription)")
        }
        print(failed == 0 ? "All \(cases.count) passed" : "\(failed) of \(cases.count) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
