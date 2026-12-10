import Cocoa

#if DEBUG
SelfTest.runIfRequested()  // exits when a self-test option is given
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
