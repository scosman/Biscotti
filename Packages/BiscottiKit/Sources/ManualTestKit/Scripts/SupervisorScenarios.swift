/// The route-supervisor scenarios of the Audio Capture script. Each is one
/// click: the app records, runs the phases (showing every cue), stops, and
/// checks the recording, its log and its status history by itself. The
/// pass rules are in `SupervisorScenarioVerdicts`.
public extension SupervisorScenario {
    /// Every scenario, in script order (automatic ones first).
    static let all: [SupervisorScenario] = [
        baseline, forceReconnect, silentSystem, outputRate,
        airPods, coreaudiodRestart, sleepWake, micMute
    ]

    /// The scenario with `id`, if there is one.
    static func with(id: String) -> SupervisorScenario? {
        all.first { $0.id == id }
    }

    static let baseline = SupervisorScenario(
        id: "ac_sup_baseline",
        label: """
        Baseline soak · automatic · 3 min
        Leave the Mac alone and quit apps that play sound.
        """,
        plan: ScenarioPlan(
            cues: [.app("Record 3 minutes with no device changes")],
            phases: [.init(cue: 0, seconds: 180)]
        )
    )

    static let forceReconnect = SupervisorScenario(
        id: "ac_sup_force_reconnect",
        label: """
        Force Reconnect · automatic · 30 s
        Quit apps that play sound.
        """,
        plan: ScenarioPlan(
            cues: [
                .app("Record normally"),
                .app("Force Reconnect both tracks")
            ],
            phases: [
                .init(cue: 0, seconds: 10),
                .init(cue: 1, seconds: 20, action: .forceReconnect)
            ]
        )
    )

    static let silentSystem = SupervisorScenario(
        id: "ac_sup_silent_system",
        label: """
        Silent Mac audio warning · automatic · 40 s
        Quit apps that play sound: Mac audio must go fully silent.
        """,
        plan: ScenarioPlan(
            cues: [
                .app("Tone playing"),
                .app("Tone silenced (silentSystemAudio expected after about 10 s)"),
                .app("Tone resumed (the warning should clear)")
            ],
            phases: [
                .init(cue: 0, seconds: 10),
                .init(cue: 1, seconds: 20, action: .silenceTone),
                .init(cue: 2, seconds: 10, action: .resumeTone)
            ]
        )
    )

    static let outputRate = SupervisorScenario(
        id: "ac_sup_output_rate",
        label: """
        Output sample-rate change · automatic · 35 s
        Changes the current sound output's sample rate (built-in speakers work) and puts it back afterwards, also if you press Stop or quit.
        """,
        plan: ScenarioPlan(
            cues: [
                .app("Tone playing at the output's current rate"),
                .app("Output set to its other rate (48 ↔ 44.1 kHz)"),
                .app("Output set back to its original rate")
            ],
            phases: [
                .init(cue: 0, seconds: 10),
                .init(cue: 1, seconds: 12, action: .changeOutputRate),
                .init(cue: 2, seconds: 12, action: .restoreOutputRate)
            ]
        )
    )

    static let airPods = SupervisorScenario(
        id: "ac_sup_airpods",
        label: """
        AirPods in and out · you · about 1½ min
        Before Run: AirPods in their case, lid closed, paired with this Mac.
        Talk throughout. The timings are a guide; press Stop when you are done.
        """,
        plan: ScenarioPlan(
            cues: [
                .human("Keep talking; AirPods stay in the case"),
                .human("Take the AirPods out and put them in your ears"),
                .human("Put them back in the case and close the lid"),
                .human("Take them out and put them in again"),
                .human("Back in the case, close the lid"),
                .human("Keep talking a few seconds, then press Stop")
            ],
            phases: [
                .init(cue: 0, seconds: 8),
                .init(cue: 1, seconds: 15),
                .init(cue: 2, seconds: 15),
                .init(cue: 3, seconds: 15),
                .init(cue: 4, seconds: 15),
                .init(cue: 5, seconds: 90, endsOn: .stopPressed)
            ]
        )
    )

    static let coreaudiodRestart = SupervisorScenario(
        id: "ac_sup_coreaudiod_restart",
        label: """
        coreaudiod restart · you · about 1 min
        Before Run: open Terminal. Talk throughout.
        The app switches the sound output to another device and back by itself (and puts it back if you press Stop or quit).
        """,
        plan: ScenarioPlan(
            cues: [
                .human("Paste and run this in Terminal (it asks for your password):", command: "sudo killall coreaudiod"),
                .app("Wait for audio to come back"),
                .app("Switch the sound output to another device"),
                .app("Switch the sound output back"),
                .human("Keep talking a few seconds, then press Stop")
            ],
            phases: [
                .init(cue: 0, seconds: 60, endsOn: .coreaudiodRestart),
                .init(cue: 1, seconds: 8),
                .init(cue: 2, seconds: 6, action: .switchOutputAway),
                .init(cue: 3, seconds: 6, action: .switchOutputBack),
                .init(cue: 4, seconds: 60, endsOn: .stopPressed)
            ]
        )
    )

    static let sleepWake = SupervisorScenario(
        id: "ac_sup_sleep_wake",
        label: """
        Sleep and wake · you · about 1 min
        Use the built-in display only: with an external display, closing the lid does not sleep the Mac.
        Talk throughout.
        """,
        plan: ScenarioPlan(
            cues: [
                .human("Keep talking"),
                .human("Close the lid, wait about 15 s, open it and unlock"),
                .human("Keep talking 5 seconds or more, then press Stop")
            ],
            phases: [
                .init(cue: 0, seconds: 8),
                .init(cue: 1, seconds: 120, endsOn: .wake),
                .init(cue: 2, seconds: 60, endsOn: .stopPressed)
            ]
        )
    )

    static let micMute = SupervisorScenario(
        id: "ac_sup_mic_mute",
        label: """
        Mic mute warning · you · about 40 s
        Talk throughout. The app mutes the input itself when the input allows it, otherwise it asks you to; it puts the input's mute setting back afterwards, also if you press Stop or quit.
        """,
        plan: ScenarioPlan(
            cues: [
                .human("Keep talking"),
                .human(
                    "Mic muted: by the app, or by you if asked (mute switch, Audio MIDI Setup → input → Mute, "
                        + "or by setting input volume to zero in settings)"
                ),
                .human("Mic unmuted: by the app, or by you if asked"),
                .human("Keep talking a few seconds, then press Stop")
            ],
            phases: [
                .init(cue: 0, seconds: 8),
                .init(cue: 1, seconds: 14, action: .muteMic),
                .init(cue: 2, seconds: 8, action: .unmuteMic),
                .init(cue: 3, seconds: 60, endsOn: .stopPressed)
            ]
        )
    )
}
