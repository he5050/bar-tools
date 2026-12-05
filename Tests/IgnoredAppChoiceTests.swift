import Foundation

@main
enum IgnoredAppChoiceTests {
    static func main() {
        let choices = IgnoredAppChoice.make(
            bundleIDs: ["com.example.alpha", "com.example.beta"],
            displayNames: [
                "com.example.alpha": "Shared App",
                "com.example.beta": "Shared App"
            ]
        )

        precondition(choices.map(\.id) == ["com.example.alpha", "com.example.beta"])
        precondition(choices.map(\.title) == [
            "Shared App (com.example.alpha)",
            "Shared App (com.example.beta)"
        ])
        print("PASS: ignored app choices keep bundle identity with duplicate names")
    }
}
