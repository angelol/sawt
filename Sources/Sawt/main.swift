import Cocoa

SelfTest.runIfRequested()  // exits when a self-test option is given

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
