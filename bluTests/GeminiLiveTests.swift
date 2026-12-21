import Foundation
import Testing
@testable import blu

/// Message shapes from Google's Live Interactions guide and the types of its SDK; the error is a real server's answer.
@Suite("Gemini Live protocol")
struct GeminiLiveProtocolTests {
    private func json(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func createsASessionWithTheDelegationFunction() throws {
        let create = try json(GeminiLiveWire().sessionStart(instructions: "hi", model: "picked"))
        #expect(create["event_type"] as? String == "interaction.create")
        #expect(create["model"] as? String == "picked")
        #expect(create["store"] as? Bool == false)
        #expect(create["system_instruction"] as? String == "hi")
        let tool = try #require((create["tools"] as? [[String: Any]])?.first)
        #expect(tool["type"] as? String == "function")
        #expect(tool["name"] as? String == GeminiLiveProtocol.delegateFunction)
        let audio = (create["generation_config"] as? [String: Any])?["audio_config"] as? [String: Any]
        #expect(audio?["input_stream"] as? String == "audio/pcm;rate=16000")
        // The voice prompt says how to use the function by the same name.
        #expect(BuiltInPrompts.text(.voice).contains(GeminiLiveProtocol.delegateFunction))
    }

    @Test func decodesEvents() {
        var wire = GeminiLiveWire()
        #expect(wire.decode(#"{"event_type":"interaction.created","interaction_id":"i1"}"#) == [.started(sessionId: "i1")])
        #expect(wire.decode(#"{"event_type":"output.audio.append","data":"AQID"}"#) == [.outputAudio(Data([1, 2, 3]))])
        #expect(wire.decode(#"{"event_type":"output.interrupted"}"#) == [.interrupted])
        #expect(wire.decode(#"{"event_type":"interaction.completed"}"#) == [.closed(reason: nil)])
        #expect(wire.decode(#"{"event_type":"interaction.status_update","status":"idle"}"#) == [.other(type: "interaction.status_update")])
        #expect(wire.decode(#"{"event_type":"interaction.status_update","status":"failed"}"#) == [.closed(reason: "failed")])
        #expect(wire.decode(#"{"error":{"message":"API key not valid.","code":"invalid_request"},"event_type":"error"}"#)
                == [.error(LiveError(code: "invalid_request", message: "API key not valid.", clientEventId: nil))])
        #expect(wire.decode(#"{"events":[{"event_type":"output.interrupted"},{"event_type":"usage_update"}]}"#)
                == [.interrupted, .other(type: "usage_update")])
        #expect(wire.decode("not json").isEmpty)
    }

    @Test func transcriptsBelongToWhoeverSpeaks() {
        var wire = GeminiLiveWire()
        _ = wire.decode(#"{"event_type":"output.transcript.start","transcript_id":"t1","source":"user"}"#)
        _ = wire.decode(#"{"event_type":"output.transcript.start","transcript_id":"t2","source":"model"}"#)
        #expect(wire.decode(#"{"event_type":"output.transcript.delta","transcript_id":"t1","text":"Blue","transcription_type":"final"}"#)
                == [.inputTranscript(LiveTranscriptFragment(text: "Blue", startMs: 0, endMs: 0))])
        #expect(wire.decode(#"{"event_type":"output.transcript.delta","transcript_id":"t2","text":"Sure"}"#)
                == [.outputTranscript(LiveTranscriptFragment(text: "Sure", startMs: 0, endMs: 0))])
        #expect(wire.decode(#"{"event_type":"output.transcript.delta","transcript_id":"t1","text":"Bl","transcription_type":"interim"}"#)
                == [.other(type: "output.transcript.delta")])
    }

    /// A call takes one result; what comes later about the same request is a text turn.
    @Test func theFirstAnswerIsTheResultOfTheCall() throws {
        var wire = GeminiLiveWire()
        #expect(wire.decode(#"{"event_type":"function_call","call_id":"c1","name":"delegate_to_app","arguments":{"words":"Blue, make a menu"}}"#)
                == [.delegated(id: "c1", words: "Blue, make a menu")])
        let result = try json(wire.context(.say, #"{"event":"app_reply"}"#, delegationId: "c1"))
        #expect(result["event_type"] as? String == "function_result")
        #expect(result["call_id"] as? String == "c1")
        #expect((result["result"] as? [String: Any])?["event"] as? String == "app_reply")

        let later = try json(wire.context(.say, "Done", delegationId: "c1"))
        #expect(later["event_type"] as? String == "input")
        #expect(later["mode"] as? String == "queue")
        #expect((later["content"] as? [[String: Any]])?.first?["text"] as? String == "Done")
        #expect(try json(wire.context(.note, "x", delegationId: nil))["mode"] as? String == "silent")
        #expect(try json(wire.context(.hush, "x", delegationId: nil))["mode"] as? String == "silent")
    }
}

@Suite("Gemini Live session")
@MainActor
struct GeminiLiveSessionTests {
    typealias Rig = LiveVoiceSessionTests.Rig

    private func started() async -> Rig {
        let rig = Rig(gemini: "key")
        rig.session.model = { "gemini-live-1" }
        await rig.session.start()
        rig.transports.last?.push(["event_type": "interaction.created", "interaction_id": "i1"])
        #expect(await waitUntil { rig.session.state == .listening })
        return rig
    }

    @Test func thePickedModelNeedsItsOwnKey() async {
        let rig = Rig()
        rig.session.model = { "gemini-live-1" }
        #expect(!rig.session.hasAPIKey)
        #expect(rig.session.unavailableReason == VoiceProvider.gemini.noKeyReason)
        await rig.session.start()
        #expect(rig.session.state == .error)
        #expect(rig.transports.isEmpty)
    }

    @Test func streamsTheMicrophoneAt16kHz() async {
        let rig = await started()
        #expect(rig.audio.inputSampleRate == 16_000)
        #expect(rig.transport.sent("interaction.create").first?["system_instruction"] as? String == "test instructions")
        rig.audio.capture(Data([1, 0]))
        #expect(await waitUntil { rig.transport.sent("input.audio.append").count == 1 })
    }

    @Test func aCallIsADelegationWithItsWords() async {
        let rig = await started()
        rig.transport.push(["event_type": "function_call", "call_id": "c1", "name": "delegate_to_app",
                            "arguments": ["words": "Blue, make a menu"]])
        #expect(await waitUntil { rig.delegate.delegations.count == 1 })
        #expect(rig.delegate.delegations.first?.id == "c1")
        #expect(rig.delegate.delegations.first?.transcript == "Blue, make a menu")
        rig.session.say("Got it", delegationId: "c1")
        #expect(await waitUntil { rig.transport.sent("function_result").count == 1 })
    }

    /// The transcript of a request may come when the answer is already playing: only the provider's signal interrupts.
    @Test func aLateTranscriptDoesNotCutTheAnswer() async {
        let rig = await started()
        rig.transport.push(["event_type": "output.audio.append", "data": Data([1, 2]).base64EncodedString()])
        #expect(await waitUntil { rig.session.state == .speaking })
        rig.transport.push(["event_type": "output.transcript.start", "transcript_id": "t1", "source": "user"])
        rig.transport.push(["event_type": "output.transcript.delta", "transcript_id": "t1", "text": "Blue"])
        await pause()
        #expect(rig.audio.flushCount == 0)
        rig.transport.push(["event_type": "output.interrupted"])
        #expect(await waitUntil { rig.audio.flushCount == 1 })
        #expect(rig.session.state == .interrupted)
    }

    /// The server closes the socket when it moves the session: the voice comes back with a new one.
    @Test func comesBackAfterTheServerDrains() async {
        let rig = await started()
        rig.transport.push(["event_type": "interaction.requires_reconnection"])
        rig.transport.close()
        #expect(await waitUntil { rig.transports.count == 2 })
        let second = rig.transport
        #expect(await waitUntil { second.sent("interaction.create").count == 1 })
    }

    @Test func deletingTheOtherKeyKeepsTheVoiceOn() async {
        let rig = await started()
        rig.session.deleteAPIKey(for: .openai)
        #expect(rig.session.state == .listening)
        rig.session.deleteAPIKey(for: .gemini)
        #expect(rig.session.state == .off)
        #expect(rig.session.unavailableReason == VoiceProvider.gemini.noKeyReason)
    }
}
