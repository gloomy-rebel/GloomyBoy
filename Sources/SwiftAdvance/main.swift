import AppKit

let arguments = CommandLine.arguments
if arguments.count == 3 && arguments[1] == "--make-iconset" {
    do {
        try IconRenderer.writeIconset(to: URL(fileURLWithPath: arguments[2]))
        exit(0)
    } catch {
        FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
