import Foundation

signal(SIGPIPE, SIG_IGN)

// Only one helper per user may capture. A process that has called ScreenCaptureKit even once (the first call
// is SCShareableContent) interrupts the streams of every other helper when it exits, however it exits.
// So a second helper must leave before it creates `BotHelper`, and this check comes first.
switch CaptureLock.take() {
case .held: break
case .heldByAnother:
    RecordWriter().log("another mac-helper is already capturing this Mac. This one exits.")
    exit(exitBusy)
case .unavailable(let reason):
    RecordWriter().log("no guard against a second helper: \(reason)")
}

let helper = BotHelper()
helper.start()

// Ctrl+C in the terminal that runs the bridge reaches the helper too, as SIGINT, before the bridge can stop it.
let leaving = [SIGTERM, SIGINT].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler { helper.leave(128 + number) }
    source.resume()
    return source
}

Thread.detachNewThread {
    while let line = readLine(strippingNewline: true) {
        if let command = Command(line: line) { helper.handle(command) }
    }
    helper.leave(0)
}

dispatchMain()
