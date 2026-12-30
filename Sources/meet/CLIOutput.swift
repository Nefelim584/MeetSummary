import Foundation
import MeetingCore

enum CLIOutput {
    static func printJSON<T: Encodable>(_ value: T) throws {
        printData(try CLIJSON.encode(value))
    }

    static func printData(_ data: Data) {
        FileHandle.standardOutput.write(data)
        if data.last != 0x0A {
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }

    static func printProgress(_ message: String) {
        FileHandle.standardError.write(Data(("[meet] " + message + "\n").utf8))
    }

    static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}

extension String {
    func padded(_ length: Int) -> String {
        if count >= length {
            return self
        }
        return self + String(repeating: " ", count: length - count)
    }
}
