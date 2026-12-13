import CoreAudio
import Testing
@testable import AudioCapture

/// The live listener source registers exactly the three listeners the
/// functional spec names (§5), each sending its poke.
@Suite("CoreAudioEventSource")
struct CoreAudioEventSourceTests {
    @Test("three system-object listeners, each with the spec's poke")
    func registrations() {
        let table = CoreAudioEventSource.registrations
        // map(\.selector) is evaluated outside #expect: inside the macro a
        // rethrowing call with a key-path argument counts as throwing.
        let selectors = table.map(\.selector)
        #expect(selectors == [
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyServiceRestarted
        ])

        let output = table[0].poke
        #expect(output.structural == [.system])
        #expect(output.mode == .followRoute)
        #expect(!output.reregistersListeners)

        let input = table[1].poke
        #expect(input.structural == [.mic])
        #expect(input.mode == .followRoute)
        #expect(!input.reregistersListeners)

        let restart = table[2].poke
        #expect(restart.structural == [.mic, .system])
        #expect(restart.mode == .rebuild)
        #expect(restart.reregistersListeners)
    }

    @Test("a source that was never started registers nothing and reports nothing missing")
    func unstartedSource() {
        let source = CoreAudioEventSource()
        source.reregister()
        #expect(!source.hasMissingListeners)
        source.stop()
        #expect(!source.hasMissingListeners)
    }
}
