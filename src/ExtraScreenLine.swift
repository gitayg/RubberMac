import Foundation

// The way the picture takes to the other computer: straight to its IT-AI agent (ExtraScreenLink), or over SSH to a player
// there (ExtraScreenPlayer).
protocol ExtraScreenLine: AnyObject {
    // done says whether all of it went out. The next frame isn't sent before.
    func send(_ data: Data, done: @escaping (Bool) -> Void)
    // Nothing more is coming. Called once, after the last send.
    func finish()
    // Ends the picture now.
    func stop()
    // How it ended, once.
    var ended: AsyncStream<ExtraScreenEnd> { get }
}

enum ExtraScreenEnd: Equatable {
    // Someone closed it on the other computer, so it stays off.
    case byHand
    case lost(String)
    // The other computer wants a new ticket before it shows anything more.
    case needsTicket(String)
    // Connecting again won't help.
    case failed(String)
}
