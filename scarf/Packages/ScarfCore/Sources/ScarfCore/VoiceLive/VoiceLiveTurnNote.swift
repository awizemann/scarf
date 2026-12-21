import Foundation

/// Hermes's per-turn note for a delegation from a live spoken conversation,
/// vendored because ACP has no voice-live surface to ask Hermes for it.
///
/// Source: `VOICE_LIVE_TURN_NOTE` and `voice_live_turn_note(context)` at
/// `speech/voice/live_policy.py:93-112` @ v1.0.8 (reworded in v1.0.3 and
/// again in v1.0.4). Scarf only SENDS it and never looks for it in stored
/// history, so one wording serves every host. In Hermes's own clients
/// (tui_gateway, `prompt.submit {surface: "voice-live"}`,
/// `tui_gateway/methods_prompt.py:541, 582-588`) the note is prepended to
/// the MODEL input only. Scarf gets the same effect over ACP by sending it
/// as an embedded-resource context note (``ACPContextNote``).
///
/// **Refresh this text in every Hermes release audit** — a contract test
/// pins it byte-for-byte to the tag.
public enum VoiceLiveTurnNote {
    /// `VOICE_LIVE_TURN_NOTE` — `speech/voice/live_policy.py:93-103` @ v1.0.8.
    public static let note =
        "[Note: this message is a delegation from a live spoken conversation. The text is a voice "
        + "transcript (it may contain mis-hearings, hesitations and later corrections; use the latest "
        + "intent). Your reply will be spoken aloud: answer in plain conversational sentences, start with "
        + "the answer itself, keep it short (a few sentences unless the user asked for detail), no "
        + "markdown, no lists, no code blocks, no URLs or file paths read out. Say each number once with "
        + "one unit system (\"about 8 degrees\", not both Celsius and Fahrenheit). Do the work with "
        + "your tools as usual (a question you can answer from what you know needs none); only the final "
        + "facts need to be spoken. Do not claim an action succeeded "
        + "before it actually did.]"

    /// The embedded resource's URI. Hermes shows its last path segment in
    /// the "[Attached file: voice-live-turn-note]" header of the model input.
    public static let uri = "scarf://voice-live/voice-live-turn-note"

    /// `voice_live_turn_note(context)` — `speech/voice/live_policy.py:106-112`.
    public static func text(context: String) -> String {
        let trimmed = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return note }
        return "\(note)\n[Recent spoken conversation, newest last:\n\(trimmed)]"
    }

    /// The note (with the recent spoken exchange) as ACP context.
    public static func contextNote(context: String) -> ACPContextNote {
        ACPContextNote(uri: uri, text: text(context: context))
    }
}

/// The chained engine's per-turn note (``ChainedVoiceEngine``).
///
/// Scarf's own wording, NOT vendored from Hermes: Hermes has no note for its
/// chained mode (the desktop's chained loop sends the transcript as a plain
/// prompt), and `VOICE_LIVE_TURN_NOTE` is about a delegation from a live
/// voice model, while in the chained path a text-to-speech voice reads the
/// reply out VERBATIM. What stays the same is
/// the useful half: the prompt is a transcript that may contain mis-hearings,
/// and the answer must be short, plain, spoken prose with no markdown.
///
/// Like ``VoiceLiveTurnNote`` it rides the model input as an embedded
/// resource; the persisted user row is the spoken words alone.
public enum VoiceChainedTurnNote {
    public static let note =
        "[Note: this message came from a spoken conversation. The text is a speech-to-text transcript "
        + "(it may contain mis-hearings and hesitations; use the latest intent). Your reply will be read "
        + "aloud word for word by a text-to-speech voice: answer in plain conversational sentences, keep "
        + "it short (a few sentences unless the user asked for detail), no markdown, no lists, no code "
        + "blocks, and no URLs. Do the work with your tools as usual; only the final facts need to be "
        + "spoken. Do not claim an action succeeded before it actually did.]"

    /// Hermes shows the last path segment in the "[Attached file: …]" header
    /// of the model input.
    public static let uri = "scarf://voice-chained/voice-chained-turn-note"

    public static func text(context: String) -> String {
        let trimmed = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return note }
        return "\(note)\n[Recent spoken conversation, newest last:\n\(trimmed)]"
    }

    public static func contextNote(context: String) -> ACPContextNote {
        ACPContextNote(uri: uri, text: text(context: context))
    }
}
