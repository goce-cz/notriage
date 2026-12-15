import AppKit

// Notriage menu bar app.
//   NotriageApp              live data from GitHub (through `gh`), state in ~/Library/Application Support/Notriage
//   NotriageApp --demo       built-in sample data, nothing saved
//   NotriageApp --render <file.png> [--live] [--tab name] [--dark|--light] [--snoozing N] [--done-pending] [--drag DX] [--select N] [--expand] [--toast text]
//                            draw the panel with demo data to a PNG and exit
//   NotriageApp --selfcheck  run the key handling and state checks and exit

let arguments = CommandLine.arguments

MainActor.assumeIsolated {
    if arguments.contains("--selfcheck") { exit(SelfCheck.run() ? 0 : 1) }
    if arguments.contains("--render") { exit(Renderer.run(arguments)) }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate(demo: arguments.contains("--demo"))
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
