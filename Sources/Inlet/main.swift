import AppKit

let cliArgs = Array(CommandLine.arguments.dropFirst())
if let first = cliArgs.first, !first.hasPrefix("-") {
    exit(CLI.run(cliArgs))
}

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
