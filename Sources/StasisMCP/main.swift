import Foundation
import ScoutBridge

let options = CommandLine.arguments.dropFirst()
let bridge = Bridge(notes: options.contains("--notes"), chromeTabs: options.contains("--chrome-tabs"),
                    chromeTitles: options.contains("--chrome-titles"))
while let line = readLine() {
    if let reply = await bridge.reply(line) {
        try FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
    }
}
