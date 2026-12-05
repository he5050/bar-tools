import Foundation

@main
enum BackupDocumentTests {
    private static let validCurrent = Data(#"""
    {
      "version": 1,
      "hidden": {"apps": ["com.example.hidden"], "systemItems": [2], "ignored": ["com.example.ignored"]},
      "shelf": [{"path": "/Applications/Example.app", "name": "Example"}],
      "preferences": {"hoverOpen": true, "hoverDelay": 0.6, "closeOnResign": true, "rememberPanelFrame": true, "searchEnabled": false, "boardOrder": ["app:com.example.hidden"], "openPanelKey": {"keyCode": 11, "modifiers": 262400}, "toggleMenuBarKey": {"keyCode": 4, "modifiers": 262400}}
    }
    """#.utf8)

    static func main() throws {
        let current = try BackupDocument.decode(validCurrent)
        precondition(current.hidden.apps == ["com.example.hidden"])
        precondition(current.hidden.systemItems == [2])
        precondition(current.hidden.ignored == ["com.example.ignored"])
        precondition(current.shelf == [BackupDocument.ShelfItem(path: "/Applications/Example.app", name: "Example")])

        let legacy = try BackupDocument.decode(Data(#"{"version":1,"hidden":{"apps":["com.example.hidden"],"systemItems":[]},"shelf":[],"preferences":{"hoverOpen":true,"hoverDelay":0.6,"closeOnResign":true,"rememberPanelFrame":true,"searchEnabled":false,"boardOrder":[],"openPanelKey":{"keyCode":11,"modifiers":262400},"toggleMenuBarKey":{"keyCode":4,"modifiers":262400}}}"#.utf8))
        precondition(legacy.hidden.ignored == nil, "legacy v1 backup may omit ignored")

        let invalidFixtures = [
            #"{"version":1,"hidden":{"systemItems":[]},"shelf":[],"preferences":{}}"#,
            #"{"version":1,"hidden":{"apps":[]},"shelf":[],"preferences":{}}"#,
            #"{"version":1,"hidden":{"apps":"bad","systemItems":[]},"shelf":[],"preferences":{}}"#,
            #"{"version":1,"hidden":{"apps":[],"systemItems":[]},"shelf":[],"preferences":{"hoverOpen":true}}"#,
            #"{"version":2,"hidden":{"apps":[],"systemItems":[]},"shelf":[],"preferences":{}}"#,
            #"{"version":1,"hidden":{"apps":[],"systemItems":[]},"shelf":{},"preferences":{}}"#,
            #"{"version":1,"hidden":{"apps":[],"systemItems":[]},"shelf":[],"preferences":[]}"#
        ]
        for fixture in invalidFixtures {
            do {
                _ = try BackupDocument.decode(Data(fixture.utf8))
                preconditionFailure("invalid backup was accepted: \(fixture)")
            } catch is DecodingError {
                continue
            } catch BackupError.invalidFormat {
                continue
            }
        }
        print("PASS: backup decoder accepts supported versions and rejects malformed documents")
    }
}
