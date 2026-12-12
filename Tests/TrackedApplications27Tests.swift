import Foundation

@main
struct TrackedApplications27Tests {
    static func main() throws {
        let original: [Any] = [
            ["bundle": ["_0": "com.example.allowed"]],
            ["location": ["bundle": ["_0": "com.example.allowed"]],
             "menuItemLocations": ["one", "two"], "isAllowed": true, "futureField": "preserved"],
            ["adhocBinary": ["_0": ["relative": "file:///tmp/test.app"]]],
            ["location": ["adhocBinary": ["_0": ["relative": "file:///tmp/test.app"]]],
             "menuItemLocations": [], "isAllowed": true],
            ["bundle": ["_0": "com.example.user-disabled"]],
            ["location": ["bundle": ["_0": "com.example.user-disabled"]],
             "menuItemLocations": [], "isAllowed": false],
        ]
        let denied = TrackedApplications27.settingAllowed(false, for: ["com.example.allowed"], in: original)
        precondition(denied.changed == ["com.example.allowed"])
        precondition(TrackedApplications27.allowedStates(in: denied.array)["com.example.allowed"] == false)
        precondition(TrackedApplications27.allowedStates(in: denied.array)["com.example.user-disabled"] == false)
        precondition(denied.array[3] as? [String: Any] != nil, "Unknown entry must be preserved")
        let fields = denied.array[1] as? [String: Any]
        precondition(fields?["futureField"] as? String == "preserved")
        precondition(denied.array[2] as? [String: Any] != nil, "Ad-hoc entries must be preserved")

        let restored = TrackedApplications27.settingAllowed(true, for: ["com.example.allowed"], in: denied.array)
        precondition(TrackedApplications27.allowedStates(in: restored.array)["com.example.allowed"] == true)
        precondition(TrackedApplications27.allowedStates(in: restored.array)["com.example.user-disabled"] == false)

        let roundTrip = try TrackedApplications27.decode(TrackedApplications27.encode(restored.array))
        precondition(TrackedApplications27.allowedStates(in: roundTrip ?? []) ==
                     TrackedApplications27.allowedStates(in: original))
        print("PASS: per-app allow-list preserves user-disabled, ad-hoc and unknown entries")
    }
}
