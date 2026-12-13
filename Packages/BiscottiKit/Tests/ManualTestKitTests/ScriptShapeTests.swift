import ManualTestKit
import Testing

@Suite("Test-script structural invariants")
struct ScriptShapeTests {
    @Test("Audio Capture script has a non-empty id and title")
    func audioCaptureIdentity() {
        let script = TestScript.audioCapture
        #expect(!script.id.isEmpty)
        #expect(!script.title.isEmpty)
        #expect(script.id == "audio_capture")
    }

    @Test("Transcription script has a non-empty id and title")
    func transcriptionIdentity() {
        let script = TestScript.transcription
        #expect(!script.id.isEmpty)
        #expect(!script.title.isEmpty)
        #expect(script.id == "transcription")
    }

    @Test("Audio Capture script has exactly 24 steps")
    func audioCaptureStepCount() {
        #expect(TestScript.audioCapture.steps.count == 24)
    }

    @Test("Transcription script has exactly 21 steps")
    func transcriptionStepCount() {
        #expect(TestScript.transcription.steps.count == 21)
    }

    /// Saved manual results must use these stable IDs.
    @Test("Audio Capture step IDs match the canonical set")
    func audioCaptureStepIDs() {
        let ids = Set(TestScript.audioCapture.steps.map(\.id))
        let expected: Set = [
            "ac_request_permissions",
            "ac_two_dialogs",
            "ac_timed_capture",
            "ac_start_recording",
            "ac_stop_recording",
            "ac_files_exist",
            "ac_playback_mic",
            "ac_playback_system",
            "ac_route_change",
            "ac_device_sample_rate",
            "ac_meet_close_midcapture",
            "ac_meet_open_midcapture",
            "ac_mega_setup",
            "ac_mega_voice",
            "ac_mega_timing",
            "ac_crash_safety_setup",
            "ac_crash_safety_check",
            "ac_plain_baseline",
            "ac_output_format_change",
            "ac_output_format_check",
            "ac_airpods_flap",
            "ac_coreaudiod_restart_capture",
            "ac_sleep_wake",
            "ac_status_warnings"
        ]
        #expect(ids == expected)
    }

    @Test("Transcription step IDs match the canonical set")
    func transcriptionStepIDs() {
        let ids = Set(TestScript.transcription.steps.map(\.id))
        let expected: Set = [
            "tx_clear_cache",
            "tx_model_download",
            "tx_model_disk",
            "tx_ai_test_passed",
            "tx_apple_status",
            "tx_apple_install",
            "tx_apple_transcribe",
            "tx_apple_no_prompt",
            "tx_apple_output_ok",
            "tx_fluid_cohere_download",
            "tx_fluid_cohere_first_load",
            "tx_fluid_cohere_transcribe",
            "tx_fluid_cohere_output_ok",
            "tx_fluid_parakeet_download",
            "tx_fluid_parakeet_first_load",
            "tx_fluid_parakeet_transcribe",
            "tx_fluid_parakeet_output_ok",
            "tx_fluid_parakeet_vocab",
            "tx_fluid_parakeet_vocab_ok",
            "tx_fluid_cohere_delete",
            "tx_fluid_parakeet_delete"
        ]
        #expect(ids == expected)
    }

    @Test("Cut transcription steps are absent")
    func cutTranscriptionStepsAbsent() {
        let ids = Set(TestScript.transcription.steps.map(\.id))
        let cutIDs = [
            "tx_transcribe",
            "tx_speakers",
            "tx_no_hallucination",
            "tx_custom_vocab",
            "tx_crash_setup",
            "tx_crash_host_survives",
            "tx_crash_retry",
            "tx_fluid_parakeet_ctc_upgrade",
            "tx_fluid_retranscribe"
        ]
        for cutID in cutIDs {
            #expect(!ids.contains(cutID), "Cut step '\(cutID)' should not be in the transcription script")
        }
    }

    @Test("Every step ID in Audio Capture is non-empty")
    func audioCaptureStepIDsNonEmpty() {
        for step in TestScript.audioCapture.steps {
            #expect(!step.id.isEmpty, "Empty step ID in Audio Capture script")
        }
    }

    @Test("Every step ID in Transcription is non-empty")
    func transcriptionStepIDsNonEmpty() {
        for step in TestScript.transcription.steps {
            #expect(!step.id.isEmpty, "Empty step ID in Transcription script")
        }
    }

    @Test("Local LLM script has a non-empty id and title")
    func localLLMIdentity() {
        let script = TestScript.localLLM
        #expect(!script.id.isEmpty)
        #expect(!script.title.isEmpty)
        #expect(script.id == "local_llm")
    }

    @Test("Local LLM script has exactly 24 steps")
    func localLLMStepCount() {
        #expect(TestScript.localLLM.steps.count == 24)
    }

    @Test("Local LLM step IDs match the canonical set")
    func localLLMStepIDs() {
        let ids = Set(TestScript.localLLM.steps.map(\.id))
        let expected: Set = [
            "llm_model_download",
            "llm_model_disk",
            "llm_ai_tests_passed",
            "llm_xpc_inference",
            "llm_chat_system",
            "llm_chat_system_quality",
            "llm_sample_transcript",
            "llm_summarize_run",
            "llm_summarize_quality",
            "llm_action_items_run",
            "llm_action_items_quality",
            "llm_speaker_names_run",
            "llm_speaker_names_quality",
            "llm_thinking_run",
            "llm_thinking_mode",
            "llm_streaming_run",
            "llm_streaming_channels",
            "llm_kv_reuse_info",
            "llm_kv_reuse",
            "llm_kv_reuse_quality",
            "llm_e2b_download",
            "llm_e2b_kv_reuse",
            "llm_e2b_kv_reuse_quality",
            "llm_reclamation"
        ]
        #expect(ids == expected)
    }

    @Test("Every step ID in Local LLM is non-empty")
    func localLLMStepIDsNonEmpty() {
        for step in TestScript.localLLM.steps {
            #expect(!step.id.isEmpty, "Empty step ID in Local LLM script")
        }
    }

    @Test("MCP Server script has a non-empty id and title")
    func mcpIdentity() {
        let script = TestScript.mcp
        #expect(!script.id.isEmpty)
        #expect(!script.title.isEmpty)
        #expect(script.id == "mcp_server")
    }

    @Test("MCP Server script has exactly 2 steps")
    func mcpStepCount() {
        #expect(TestScript.mcp.steps.count == 2)
    }

    @Test("MCP Server step IDs match the canonical set")
    func mcpStepIDs() {
        let ids = Set(TestScript.mcp.steps.map(\.id))
        #expect(ids == ["mcp_connect", "mcp_real_client"])
    }

    @Test("Every step ID in MCP Server is non-empty")
    func mcpStepIDsNonEmpty() {
        for step in TestScript.mcp.steps {
            #expect(!step.id.isEmpty, "Empty step ID in MCP Server script")
        }
    }

    @Test("All step IDs across all scripts are unique")
    func allStepIDsUnique() {
        let allSteps = TestScript.audioCapture.steps
            + TestScript.transcription.steps
            + TestScript.localLLM.steps
            + TestScript.mcp.steps
            + TestScript.appURLs.steps
            + TestScript.meetingDetection.steps
        let ids = allSteps.map(\.id)
        let uniqueIDs = Set(ids)
        #expect(ids.count == uniqueIDs.count, "Duplicate step IDs found")
    }

    @Test("allScripts contains all scripts")
    func allScriptsContainsAll() {
        let ids = allScripts.map(\.id)
        #expect(ids.contains("audio_capture"))
        #expect(ids.contains("transcription"))
        #expect(ids.contains("local_llm"))
        #expect(ids.contains("mcp_server"))
        #expect(ids.contains("app_urls"))
        #expect(ids.contains("meeting_detection"))
        #expect(allScripts.count == 6)
    }

    @Test("Step IDs within Audio Capture are unique")
    func audioCaptureInternalUniqueness() {
        let ids = TestScript.audioCapture.steps.map(\.id)
        #expect(ids.count == Set(ids).count)
    }

    @Test("Step IDs within Transcription are unique")
    func transcriptionInternalUniqueness() {
        let ids = TestScript.transcription.steps.map(\.id)
        #expect(ids.count == Set(ids).count)
    }

    @Test("Step IDs within Local LLM are unique")
    func localLLMInternalUniqueness() {
        let ids = TestScript.localLLM.steps.map(\.id)
        #expect(ids.count == Set(ids).count)
    }

    @Test("Step IDs within MCP Server are unique")
    func mcpInternalUniqueness() {
        let ids = TestScript.mcp.steps.map(\.id)
        #expect(ids.count == Set(ids).count)
    }
}

/// Route-supervisor additions to the Audio Capture script, in their own
/// suite for the same `type_body_length` reason as App URLs below.
@Suite("Audio Capture route-supervisor steps")
struct AudioCaptureSupervisorStepsShapeTests {
    /// The script is extended, not overhauled: these stay first, in order.
    private static let originalStepIDs = [
        "ac_request_permissions",
        "ac_two_dialogs",
        "ac_timed_capture",
        "ac_start_recording",
        "ac_stop_recording",
        "ac_files_exist",
        "ac_playback_mic",
        "ac_playback_system",
        "ac_route_change",
        "ac_device_sample_rate",
        "ac_meet_close_midcapture",
        "ac_meet_open_midcapture",
        "ac_mega_setup",
        "ac_mega_voice",
        "ac_mega_timing",
        "ac_crash_safety_setup",
        "ac_crash_safety_check"
    ]

    private static let supervisorStepIDs = [
        "ac_plain_baseline",
        "ac_output_format_change",
        "ac_output_format_check",
        "ac_airpods_flap",
        "ac_coreaudiod_restart_capture",
        "ac_sleep_wake",
        "ac_status_warnings"
    ]

    @Test("The original 17 steps come first, unchanged and in order")
    func originalStepsUnchanged() {
        let ids = TestScript.audioCapture.steps.prefix(Self.originalStepIDs.count).map(\.id)
        #expect(ids == Self.originalStepIDs)
    }

    @Test("The seven supervisor steps follow, in order, all recordable")
    func supervisorStepsAppended() {
        let steps = Array(TestScript.audioCapture.steps.dropFirst(Self.originalStepIDs.count))
        // Evaluated outside #expect: the macro wraps a call like
        // `allSatisfy(\.isRecordable)` in a closure whose rethrowing callee then
        // counts as throwing ("call can throw, but it is not marked with 'try'").
        let ids = steps.map(\.id)
        let allRecordable = steps.allSatisfy(\.isRecordable)
        #expect(ids == Self.supervisorStepIDs)
        #expect(allRecordable)
    }

    @Test("Each supervisor step is a question carrying the Supervisor log predicate")
    func supervisorStepsCarryLogPredicate() {
        let steps = TestScript.audioCapture.steps.dropFirst(Self.originalStepIDs.count)
        for step in steps {
            guard case let .humanQuestion(id, prompt) = step else {
                Issue.record("\(step.id) should be a human question")
                continue
            }
            #expect(prompt.contains("category == \"Supervisor\""), "\(id) lacks the Supervisor log predicate")
            #expect(prompt.contains("net.scosman.biscotti.audiocapture"), "\(id) lacks the audiocapture subsystem")
        }
    }
}

/// App URLs shape checks live in their own suite: the shared struct
/// would exceed `type_body_length` (250 lines) with them folded in.
@Suite("App URLs script structural invariants")
struct AppURLsScriptShapeTests {
    @Test("App URLs script has a non-empty id and title")
    func identity() {
        let script = TestScript.appURLs
        #expect(!script.id.isEmpty)
        #expect(!script.title.isEmpty)
        #expect(script.id == "app_urls")
    }

    @Test("App URLs script has exactly 30 steps")
    func stepCount() {
        #expect(TestScript.appURLs.steps.count == 30)
    }

    @Test("App URLs step IDs match the canonical set")
    func stepIDs() {
        let ids = Set(TestScript.appURLs.steps.map(\.id))
        let expected: Set = [
            "au_setup",
            "au_open_home",
            "au_home_landed",
            "au_open_meetings",
            "au_meetings_landed",
            "au_open_settings",
            "au_settings_landed",
            "au_open_search",
            "au_search_focused",
            "au_open_search_query",
            "au_search_filtered",
            "au_record_setup",
            "au_open_record",
            "au_record_started",
            "au_copy_link_setup",
            "au_open_meeting",
            "au_meeting_summary",
            "au_open_meeting_notes",
            "au_meeting_notes_landed",
            "au_open_meeting_time",
            "au_meeting_time_seek",
            "au_cold_launch_setup",
            "au_cold_launch_open",
            "au_cold_launch_check",
            "au_menubar_setup",
            "au_menubar_open",
            "au_menubar_check",
            "au_background_setup",
            "au_background_open",
            "au_background_check"
        ]
        #expect(ids == expected)
    }

    @Test("Every step ID in App URLs is non-empty")
    func stepIDsNonEmpty() {
        for step in TestScript.appURLs.steps {
            #expect(!step.id.isEmpty, "Empty step ID in App URLs script")
        }
    }

    @Test("Step IDs within App URLs are unique")
    func internalUniqueness() {
        let ids = TestScript.appURLs.steps.map(\.id)
        #expect(ids.count == Set(ids).count)
    }
}

@Suite("Meeting Detection script structural invariants")
struct MeetingDetectionScriptShapeTests {
    @Test("Meeting Detection script identity")
    func identity() {
        let script = TestScript.meetingDetection
        #expect(script.id == "meeting_detection")
        #expect(!script.title.isEmpty)
    }

    @Test("Step IDs are the md_ playbook steps, setup first and only setup unrecordable")
    func stepIDs() {
        let steps = TestScript.meetingDetection.steps
        #expect(steps.map(\.id) == [
            "md_setup",
            "md_meet_account_switch",
            "md_meet_mic_switch",
            "md_dac_route_change",
            "md_coreaudiod_restart"
        ])
        #expect(steps.filter { !$0.isRecordable }.map(\.id) == ["md_setup"])
    }

    @Test("Phases mirror the script's steps, in order, with titles")
    func phasesMirrorSteps() {
        let phases = TestScript.meetingDetectionPhases
        #expect(phases.map(\.id) == TestScript.meetingDetection.steps.map(\.id))
        #expect(phases.allSatisfy { !$0.title.isEmpty })
    }
}
