import AppKit

// Notriage menu bar app.
//   NotriageApp              live data from GitHub (through `gh`), state in ~/Library/Application Support/Notriage
//   NotriageApp --demo       built-in sample data, nothing saved (settings are kept in memory, the file is never read)
//   NotriageApp --settings <path>   use this settings file instead of ~/Library/Application Support/Notriage/settings.json
//                            (the NOTRIAGE_SETTINGS environment variable does the same; the flag wins)
//   NotriageApp --defaults-suite <name>   keep the "Return to tab" overrules of set-aside entries in this UserDefaults suite
//                            instead of the app's own defaults (NOTRIAGE_DEFAULTS_SUITE does the same; the flag wins)
//   NotriageApp --render <file.png> [--live] [--tab name] [--dark|--light] [--snoozing N] [--done-pending] [--drag DX] [--select N] [--expand] [--toast text]
//                            draw the panel with demo data to a PNG and exit
//                            Address: [--address-pending] [--picker] [--picker-query text] [--picker-down N] [--sent N] [--no-agents]
//                            Multi-select: [--mark 1,3,4] (with --snoozing N, --done-pending, --drag DX: all marked cards)
//   NotriageApp --render-settings <file.png> [--section name] [--dark|--light] [--window] [--load-error] [--changed]
//                            [--recording] [--hotkey-rejected] [--hotkey-failed] [--hotkey-none]
//                            draw the settings window's panes to PNGs and exit (see SettingsRender.swift)
//   NotriageApp --selfcheck  run the key handling, state and settings checks and exit
//   NotriageApp --notification-status   print what the system allows for banners (asks nothing) and exit;
//                            only meaningful from the bundle: build/Notriage.app/Contents/MacOS/Notriage

let arguments = CommandLine.arguments

MainActor.assumeIsolated {
    if arguments.contains("--selfcheck") { exit(SelfCheck.run() ? 0 : 1) }
    if arguments.contains("--notification-status") { exit(NotificationProbe.run()) }
    if arguments.contains("--render-settings") { exit(SettingsRenderer.run(arguments)) }
    if arguments.contains("--render") { exit(Renderer.run(arguments)) }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let settingsURL = SettingsController.settingsURL(arguments: arguments, environment: ProcessInfo.processInfo.environment)
    let delegate = AppDelegate(demo: arguments.contains("--demo"), settingsURL: settingsURL)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
