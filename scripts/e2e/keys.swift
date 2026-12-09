// Posts keyboard events like a physical keyboard, for scripts/e2e-test.sh.
//   keys rcmd-down | rcmd-up | cmd-c | cmd-end
import Cocoa

let source = CGEventSource(stateID: .hidSystemState)
func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
    let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
    e.flags = flags
    e.post(tap: .cghidEventTap)
}
let rightCmd = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)  // NX_DEVICERCMDKEYMASK
func flagsChanged(_ flags: CGEventFlags) {
    let e = CGEvent(keyboardEventSource: source, virtualKey: 54, keyDown: true)!
    e.type = .flagsChanged
    e.flags = flags
    e.post(tap: .cghidEventTap)
}
switch CommandLine.arguments.dropFirst().first ?? "" {
case "rcmd-down": flagsChanged(rightCmd)
case "rcmd-up": flagsChanged([])
case "cmd-c": post(8, down: true, flags: rightCmd); post(8, down: false, flags: rightCmd)
case "cmd-end": post(125, down: true, flags: .maskCommand); post(125, down: false, flags: .maskCommand)
default: print("usage: keys rcmd-down|rcmd-up|cmd-c|cmd-end"); exit(1)
}
usleep(50_000)
