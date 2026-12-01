import Foundation
import Testing
@testable import AetherEngine

/// AE#1150: an HDR master refused by an AirPlay receiver reached the media fallback 8 s or more after
/// AirPlay was picked, or never. Three causes: a rebuild that reopened the source only to change the
/// address, a flat five-second watchdog, and a watchdog that counted the sender's own segment fetches
/// as the receiver starting.
@MainActor
struct AirPlayReceiverStartTests {

    private func start(elapsed: Double, advanced: Double = 0, fetched: Bool = false,
                       parked: Double? = nil) -> AirPlayPlaylistDecision.ReceiverStart {
        AirPlayPlaylistDecision.receiverStart(
            elapsed: elapsed, clockAdvanced: advanced, receiverFetchedSegment: fetched,
            pausedAgainstIntentSeconds: parked, deadline: AetherEngine.airPlayProgressWatchdogSeconds)
    }

    @Test("AE#1150: an on-demand session going onto a wireless receiver swaps its item")
    func onDemandOntoReceiverSwaps() {
        #expect(AirPlayPlaylistDecision.routeChangeHop(
            sequentialOrigin: false, isLive: false,
            isCustomSource: false, customSourceIsSeekable: false, toWirelessReceiver: true) == .swapItem)
        #expect(AirPlayPlaylistDecision.routeChangeHop(
            sequentialOrigin: false, isLive: false,
            isCustomSource: true, customSourceIsSeekable: true, toWirelessReceiver: true) == .swapItem)
    }

    @Test("AE#1150: the way back to the device and a live URL session keep the rebuild")
    func wayBackAndLiveKeepTheRebuild() {
        #expect(AirPlayPlaylistDecision.routeChangeHop(
            sequentialOrigin: false, isLive: false,
            isCustomSource: false, customSourceIsSeekable: false, toWirelessReceiver: false) == .rebuild)
        #expect(AirPlayPlaylistDecision.routeChangeHop(
            sequentialOrigin: false, isLive: true,
            isCustomSource: false, customSourceIsSeekable: false, toWirelessReceiver: true) == .rebuild)
        // A forward-only live source still swaps both ways (#526).
        #expect(AirPlayPlaylistDecision.routeChangeHop(
            sequentialOrigin: false, isLive: true,
            isCustomSource: true, customSourceIsSeekable: false, toWirelessReceiver: true) == .swapItem)
    }

    @Test("AE#1150: a receiver segment fetch or a moving clock is a start")
    func fetchOrClockIsAStart() {
        #expect(start(elapsed: 0.25, fetched: true) == .started)
        #expect(start(elapsed: 0.5, advanced: 0.5) == .started)
        // A start wins over a parked player and over the deadline.
        #expect(start(elapsed: 6, fetched: true, parked: 5) == .started)
    }

    @Test("AE#1150: a player parked against play intent refuses after the grace, not after five seconds")
    func parkedPlayerRefusesAfterTheGrace() {
        let grace = AirPlayPlaylistDecision.refusalGraceSeconds
        #expect(grace < AetherEngine.airPlayProgressWatchdogSeconds)
        #expect(start(elapsed: grace, parked: grace - 0.25) == .keepWatching)
        #expect(start(elapsed: grace + 0.25, parked: grace) == .refused)
    }

    @Test("AE#1150: without a parked player the deadline is the cap")
    func deadlineIsTheCap() {
        let deadline = AetherEngine.airPlayProgressWatchdogSeconds
        #expect(start(elapsed: deadline - 0.25, advanced: 0.2) == .keepWatching)
        #expect(start(elapsed: deadline, advanced: 0.2) == .refused)
    }

    @Test("AE#1150: only a peer that is not this device counts as the receiver")
    func receiverPeerExcludesThisDevice() {
        let own: Set<String> = ["192.168.1.20", "fe80::1%en0", "127.0.0.1"]
        #expect(!HLSLocalServer.isReceiverPeer("127.0.0.1", ownAddresses: own))
        #expect(!HLSLocalServer.isReceiverPeer("127.0.0.5", ownAddresses: []))
        #expect(!HLSLocalServer.isReceiverPeer("::1", ownAddresses: []))
        #expect(!HLSLocalServer.isReceiverPeer("192.168.1.20", ownAddresses: own))
        #expect(!HLSLocalServer.isReceiverPeer("::ffff:192.168.1.20", ownAddresses: own))
        #expect(HLSLocalServer.isReceiverPeer("192.168.1.42", ownAddresses: own))
    }

    @Test("AE#1150: this device's own addresses include loopback")
    func ownAddressesIncludeLoopback() {
        #expect(HLSLocalServer.deviceOwnAddresses().contains("127.0.0.1"))
    }

    @Test("AE#1150: a fetch from this device's own player is not counted as the receiver's")
    func sendersOwnFetchIsNotTheReceiver() {
        for address in HLSLocalServer.deviceOwnAddresses() {
            #expect(!HLSLocalServer.isReceiverPeer(address, ownAddresses: HLSLocalServer.deviceOwnAddresses()))
        }
    }
}

/// AE#1150: the swap onto a receiver replaces the item the external-playback observer watches, so it
/// has to hold edges the way a rebuild does (#227). Structural, like `Issue227EveryRebuildHoldsTheEdgeTests`.
struct AirPlayItemSwapHoldsTheEdgeTests {

    private func engineSource() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/AetherEngine/AetherEngine.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func body(of function: String, in text: String) throws -> String {
        let start = try #require(text.range(of: function))
        return String(text[start.lowerBound...].prefix(4000))
    }

    @Test("AE#1150: both AirPlay item swaps raise the edge hold before swapping")
    func swapsRaiseTheHold() throws {
        let text = try engineSource()
        for function in ["private func swapsItemForAirPlayEdge(", "private func handleRefusedAirPlayMaster("] {
            let head = try body(of: function, in: text)
            let hold = try #require(head.range(of: "holdExternalPlaybackEdgesAcrossItemSwap()"))
            let swap = try #require(head.range(of: "host.swapItem("))
            #expect(hold.lowerBound < swap.lowerBound, "\(function) swaps before holding")
        }
    }

    @Test("AE#1150: the edge handler holds while a swap settles")
    func handlerHoldsDuringASwap() throws {
        let head = try body(of: "private func handleExternalPlaybackChange(", in: try engineSource())
        #expect(head.contains("sessionPreservingReloadInFlight || airPlayItemSwapSettling"))
    }
}
