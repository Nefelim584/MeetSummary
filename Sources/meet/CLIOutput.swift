import Foundation
import MeetingCore

enum CLIOutput {
    static func printJSON<T: Encodable>(_ value: T) throws {
        let data = try CLIJSON.encode(value)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }

    static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
