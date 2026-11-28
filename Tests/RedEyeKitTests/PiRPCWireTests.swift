import Foundation
import RedEyeKit
import Testing

@Suite("PiRPC Wire Tests")
struct PiRPCWireTests {
    @Test("Encodes all 33 RPC commands with exact wire types and parameters")
    func encodesAll33Commands() throws {
        let commands: [(PiRPCCommand, String)] = [
            (.prompt(message: "hi", images: [PiImageContent(data: "YWJj", mimeType: "image/png")], streamingBehavior: .followUp), "prompt"),
            (.steer(message: "pivot", images: nil), "steer"),
            (.followUp(message: "next", images: nil), "follow_up"),
            (.setSteeringMode(.oneAtATime), "set_steering_mode"),
            (.setFollowUpMode(.all), "set_follow_up_mode"),
            (.clearQueue, "clear_queue"),
            (.abort, "abort"),
            (.getState, "get_state"),
            (.getMessages, "get_messages"),
            (.getAvailableModels, "get_available_models"),
            (.setModel(provider: "anthropic", modelId: "claude-sonnet-4-5"), "set_model"),
            (.cycleModel, "cycle_model"),
            (.getAvailableThinkingLevels, "get_available_thinking_levels"),
            (.setThinkingLevel(.high), "set_thinking_level"),
            (.cycleThinkingLevel, "cycle_thinking_level"),
            (.compact(customInstructions: "keep errors"), "compact"),
            (.setAutoCompaction(enabled: false), "set_auto_compaction"),
            (.setAutoRetry(enabled: true), "set_auto_retry"),
            (.abortRetry, "abort_retry"),
            (.bash(command: "ls -la", excludeFromContext: true), "bash"),
            (.abortBash, "abort_bash"),
            (.newSession(parentSession: "/tmp/parent.jsonl"), "new_session"),
            (.switchSession(sessionPath: "/tmp/other.jsonl"), "switch_session"),
            (.setSessionName(name: "Bugfix"), "set_session_name"),
            (.getForkMessages, "get_fork_messages"),
            (.fork(entryId: "entry-1"), "fork"),
            (.clone, "clone"),
            (.getEntries(since: "entry-0"), "get_entries"),
            (.getTree, "get_tree"),
            (.getSessionStats, "get_session_stats"),
            (.getLastAssistantText, "get_last_assistant_text"),
            (.getCommands, "get_commands"),
            (.exportHTML(outputPath: "/tmp/out.html"), "export_html")
        ]

        #expect(commands.count == 33)

        var seenTypes = Set<String>()
        for (index, pair) in commands.enumerated() {
            let envelope = PiRPCCommandEnvelope(id: "cmd-\(index)", command: pair.0)
            let line = try envelope.encodeLine()
            #expect(line.hasSuffix("\n"))

            let json = try JSONDecoder().decode(JSONValue.self, from: Data(line.dropLast().utf8))
            #expect(json["id"] == .string("cmd-\(index)"))
            #expect(json["type"] == .string(pair.1))
            seenTypes.insert(pair.1)
        }
        #expect(seenTypes.count == 33)

        let promptLine = try PiRPCCommandEnvelope(
            id: "p1",
            command: .prompt(
                message: "inspect",
                images: [PiImageContent(data: "ZGF0YQ==", mimeType: "image/jpeg")],
                streamingBehavior: .steer
            )
        ).encodeLine()
        let promptJSON = try JSONDecoder().decode(JSONValue.self, from: Data(promptLine.dropLast().utf8))
        #expect(promptJSON["message"] == .string("inspect"))
        #expect(promptJSON["streamingBehavior"] == .string("steer"))
        #expect(promptJSON["images"]?.arrayValue?.first?["type"] == .string("image"))
        #expect(promptJSON["images"]?.arrayValue?.first?["mimeType"] == .string("image/jpeg"))

        let bashLine = try PiRPCCommandEnvelope(
            id: "b1",
            command: .bash(command: "pwd", excludeFromContext: true)
        ).encodeLine()
        let bashJSON = try JSONDecoder().decode(JSONValue.self, from: Data(bashLine.dropLast().utf8))
        #expect(bashJSON["command"] == .string("pwd"))
        #expect(bashJSON["excludeFromContext"] == .bool(true))

        let entriesLine = try PiRPCCommandEnvelope(
            id: "e1",
            command: .getEntries(since: "abc")
        ).encodeLine()
        let entriesJSON = try JSONDecoder().decode(JSONValue.self, from: Data(entriesLine.dropLast().utf8))
        #expect(entriesJSON["since"] == .string("abc"))
    }

    @Test("Decodes RPC responses and typed convenience payloads")
    func decodesResponsesAndPayloads() throws {
        let stateLine = """
        {"id":"1","type":"response","command":"get_state","success":true,"data":{"thinkingLevel":"medium","isStreaming":false,"isCompacting":false,"steeringMode":"one-at-a-time","followUpMode":"all","sessionFile":"/tmp/s.jsonl","sessionId":"sid-1","sessionName":"Work","autoCompactionEnabled":true,"messageCount":4,"pendingMessageCount":0}}
        """
        let stateRecord = try PiRPCInboundRecord.decode(line: stateLine)
        guard case let .response(stateResp) = stateRecord else {
            Issue.record("Expected response")
            return
        }
        let state = try stateResp.decodeSessionState()
        #expect(state.sessionId == "sid-1")
        #expect(state.thinkingLevel == .medium)
        #expect(state.steeringMode == .oneAtATime)
        #expect(state.followUpMode == .all)

        let promptLine = """
        {"id":"2","type":"response","command":"prompt","success":true,"data":{"disposition":"handled"}}
        """
        guard case let .response(promptResp) = try PiRPCInboundRecord.decode(line: promptLine) else {
            Issue.record("Expected response")
            return
        }
        #expect(try promptResp.decodePromptDisposition() == .handled)

        let clearLine = """
        {"id":"3","type":"response","command":"clear_queue","success":true,"data":{"steering":["s1"],"followUp":["f1","f2"]}}
        """
        guard case let .response(clearResp) = try PiRPCInboundRecord.decode(line: clearLine) else {
            Issue.record("Expected response")
            return
        }
        let cleared = try clearResp.decodeClearQueue()
        #expect(cleared.steering == ["s1"])
        #expect(cleared.followUp == ["f1", "f2"])

        let statsLine = """
        {"id":"4","type":"response","command":"get_session_stats","success":true,"data":{"sessionFile":"/tmp/s.jsonl","sessionId":"sid-1","userMessages":2,"assistantMessages":2,"toolCalls":1,"toolResults":1,"totalMessages":6,"tokens":{"input":10,"output":20,"cacheRead":5,"cacheWrite":0,"total":35},"cost":0.01,"contextUsage":{"tokens":35,"contextWindow":200000,"percent":0.0175}}}
        """
        guard case let .response(statsResp) = try PiRPCInboundRecord.decode(line: statsLine) else {
            Issue.record("Expected response")
            return
        }
        let stats = try statsResp.decodeSessionStats()
        #expect(stats.totalMessages == 6)
        #expect(stats.tokens.total == 35)
        #expect(stats.contextUsage?.contextWindow == 200000)

        let commandsLine = """
        {"id":"5","type":"response","command":"get_commands","success":true,"data":{"commands":[{"name":"review","description":"Code review","source":"extension","sourceInfo":{"path":"/ext.ts","source":"local","scope":"project","origin":"top-level"}}]}}
        """
        guard case let .response(commandsResp) = try PiRPCInboundRecord.decode(line: commandsLine) else {
            Issue.record("Expected response")
            return
        }
        let cmds = try commandsResp.decodeCommands()
        #expect(cmds.count == 1)
        #expect(cmds[0].name == "review")
        #expect(cmds[0].source == .extension)
        #expect(cmds[0].sourceInfo.origin == .topLevel)

        let levelsLine = """
        {"id":"6","type":"response","command":"get_available_thinking_levels","success":true,"data":{"levels":["off","medium","high","xhigh","max"]}}
        """
        guard case let .response(levelsResp) = try PiRPCInboundRecord.decode(line: levelsLine) else {
            Issue.record("Expected response")
            return
        }
        #expect(try levelsResp.decodeAvailableThinkingLevels() == [.off, .medium, .high, .xhigh, .max])

        let forkLine = """
        {"id":"7","type":"response","command":"fork","success":true,"data":{"text":"restore me","cancelled":true}}
        """
        guard case let .response(forkResp) = try PiRPCInboundRecord.decode(line: forkLine) else {
            Issue.record("Expected response")
            return
        }
        let forked = try forkResp.decodeForkResult()
        #expect(forked.text == "restore me")
        #expect(forked.cancelled == true)
        #expect(try forkResp.decodeCancelled() == true)

        let entriesLine = """
        {"id":"8","type":"response","command":"get_entries","success":true,"data":{"entries":[{"id":"e1","type":"message"}],"leafId":"e1"}}
        """
        guard case let .response(entriesResp) = try PiRPCInboundRecord.decode(line: entriesLine) else {
            Issue.record("Expected response")
            return
        }
        let entriesResult = try entriesResp.decodeEntries()
        #expect(entriesResult.leafId == "e1")
        #expect(entriesResult.entries.count == 1)

        let lastTextLine = """
        {"id":"9","type":"response","command":"get_last_assistant_text","success":true,"data":{"text":null}}
        """
        guard case let .response(lastTextResp) = try PiRPCInboundRecord.decode(line: lastTextLine) else {
            Issue.record("Expected response")
            return
        }
        #expect(try lastTextResp.decodeLastAssistantText() == nil)

        let parseErrorLine = """
        {"type":"response","command":"parse","success":false,"error":"Unexpected token"}
        """
        guard case let .response(errResp) = try PiRPCInboundRecord.decode(line: parseErrorLine) else {
            Issue.record("Expected response")
            return
        }
        #expect(errResp.id == nil)
        #expect(errResp.success == false)
        #expect(errResp.error == "Unexpected token")
    }

    @Test("Decodes all 24 wire events and ignores additive fields")
    func decodesAll24Events() throws {
        let lines: [String] = [
            #"{"type":"agent_start","extraField":123}"#,
            #"{"type":"agent_end","messages":[],"willRetry":false}"#,
            #"{"type":"agent_settled","aborted":false}"#,
            #"{"type":"turn_start"}"#,
            #"{"type":"turn_end","message":{"role":"assistant"},"toolResults":[]}"#,
            #"{"type":"message_start","message":{"role":"user"}}"#,
            #"{"type":"message_update","usage":{"input":1,"output":2,"cacheRead":0,"cacheWrite":0,"totalTokens":3,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"hi"}}"#,
            #"{"type":"message_end","message":{"role":"assistant"}}"#,
            #"{"type":"tool_execution_start","toolCallId":"tc1","toolName":"read","args":{"path":"a.swift"},"parentToolCallId":"p1"}"#,
            #"{"type":"tool_execution_update","toolCallId":"tc1","toolName":"read","args":{},"partialResult":{"ok":true}}"#,
            #"{"type":"tool_execution_end","toolCallId":"tc1","toolName":"read","result":"done","isError":false,"durationMs":12.5}"#,
            #"{"type":"queue_update","steering":["a"],"followUp":["b"]}"#,
            #"{"type":"entry_appended","entry":{"id":"e1","type":"custom"}}"#,
            #"{"type":"session_info_changed","name":"Renamed"}"#,
            #"{"type":"thinking_level_changed","level":"xhigh"}"#,
            #"{"type":"compaction_start","reason":"threshold"}"#,
            #"{"type":"compaction_end","reason":"manual","result":{"summary":"s","firstKeptEntryId":"e1","tokensBefore":100},"aborted":false,"willRetry":false}"#,
            #"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"delayMs":1000,"errorMessage":"429"}"#,
            #"{"type":"auto_retry_end","success":true,"attempt":1}"#,
            #"{"type":"summarization_retry_scheduled","attempt":1,"maxAttempts":2,"delayMs":500,"errorMessage":"timeout"}"#,
            #"{"type":"summarization_retry_attempt_start","source":"compaction","reason":"overflow"}"#,
            #"{"type":"summarization_retry_finished"}"#,
            #"{"type":"bash_execution_update","id":"b1","delta":"output\n"}"#,
            #"{"type":"extension_error","extensionPath":"ext.ts","event":"input","error":"boom"}"#
        ]

        #expect(lines.count == 24)
        var eventTypes = Set<String>()
        for line in lines {
            let record = try PiRPCInboundRecord.decode(line: line)
            guard case let .event(event) = record else {
                Issue.record("Expected event for \(line)")
                return
            }
            eventTypes.insert(event.eventType)
        }
        #expect(eventTypes.count == 24)
    }

    @Test("Decodes all 12 assistant message delta variants preserving contentIndex")
    func decodesAll12AssistantDeltaVariants() throws {
        let variants: [String] = [
            #"{"type":"start"}"#,
            #"{"type":"text_start","contentIndex":0}"#,
            #"{"type":"text_delta","contentIndex":0,"delta":"hello"}"#,
            #"{"type":"text_end","contentIndex":0,"content":"hello"}"#,
            #"{"type":"thinking_start","contentIndex":1}"#,
            #"{"type":"thinking_delta","contentIndex":1,"delta":"hmm"}"#,
            #"{"type":"thinking_end","contentIndex":1,"content":"hmm"}"#,
            #"{"type":"toolcall_start","contentIndex":2,"id":"tc-1","toolName":"bash"}"#,
            #"{"type":"toolcall_delta","contentIndex":2,"delta":"{\"command\":"}"#,
            #"{"type":"toolcall_end","contentIndex":2,"toolCall":{"type":"toolCall","id":"tc-1","name":"bash","arguments":{}}}"#,
            #"{"type":"done","reason":"stop","message":{"role":"assistant"}}"#,
            #"{"type":"error","reason":"error","error":{"role":"assistant"}}"#
        ]

        #expect(variants.count == 12)
        for (idx, payload) in variants.enumerated() {
            let line = #"{"type":"message_update","assistantMessageEvent":"# + payload + "}"
            let record = try PiRPCInboundRecord.decode(line: line)
            guard case let .event(.messageUpdate(update)) = record else {
                Issue.record("Expected message_update at \(idx)")
                return
            }
            if idx >= 1 && idx <= 9 {
                #expect(update.assistantMessageEvent.contentIndex != nil)
            }
        }
    }

    @Test("Decodes all 9 extension UI requests and encodes responses")
    func decodesAll9ExtensionUIMethodsAndEncodesResponses() throws {
        let requests: [String] = [
            #"{"type":"extension_ui_request","id":"u1","method":"select","title":"Pick","options":["a","b"],"timeout":5000}"#,
            #"{"type":"extension_ui_request","id":"u2","method":"confirm","title":"Sure?","message":"Delete?"}"#,
            #"{"type":"extension_ui_request","id":"u3","method":"input","title":"Name","placeholder":"type..."}"#,
            #"{"type":"extension_ui_request","id":"u4","method":"editor","title":"Edit","prefill":"hello"}"#,
            #"{"type":"extension_ui_request","id":"u5","method":"notify","message":"Saved","notifyType":"info"}"#,
            #"{"type":"extension_ui_request","id":"u6","method":"setStatus","statusKey":"k","statusText":"running"}"#,
            #"{"type":"extension_ui_request","id":"u7","method":"setWidget","widgetKey":"w","widgetLines":["l1"],"widgetPlacement":"aboveEditor"}"#,
            #"{"type":"extension_ui_request","id":"u8","method":"setTitle","title":"Red Eye"}"#,
            #"{"type":"extension_ui_request","id":"u9","method":"set_editor_text","text":"prefill"}"#
        ]

        #expect(requests.count == 9)
        var methods = Set<String>()
        for line in requests {
            guard case let .extensionUIRequest(req) = try PiRPCInboundRecord.decode(line: line) else {
                Issue.record("Expected extensionUIRequest")
                return
            }
            methods.insert(req.methodName)
        }
        #expect(methods.count == 9)

        let valueLine = try ExtensionUIResponse.value(id: "u1", value: "a").encodeLine()
        let valueJSON = try JSONDecoder().decode(JSONValue.self, from: Data(valueLine.dropLast().utf8))
        #expect(valueJSON["type"] == .string("extension_ui_response"))
        #expect(valueJSON["id"] == .string("u1"))
        #expect(valueJSON["value"] == .string("a"))

        let confirmLine = try ExtensionUIResponse.confirmed(id: "u2", confirmed: true).encodeLine()
        let confirmJSON = try JSONDecoder().decode(JSONValue.self, from: Data(confirmLine.dropLast().utf8))
        #expect(confirmJSON["confirmed"] == .bool(true))

        let cancelLine = try ExtensionUIResponse.cancelled(id: "u3").encodeLine()
        let cancelJSON = try JSONDecoder().decode(JSONValue.self, from: Data(cancelLine.dropLast().utf8))
        #expect(cancelJSON["cancelled"] == .bool(true))
    }

    @Test("Unknown informational event captures type only and invalid payloads throw typed error")
    func unknownEventsAndMalformedPayloads() throws {
        let unknownLine = #"{"type":"future_informational_event","secret":"do-not-store","nested":{"a":1}}"#
        let unknown = try PiRPCInboundRecord.decode(line: unknownLine)
        #expect(unknown == .unknownInformational(type: "future_informational_event"))

        #expect(throws: PiRPCDecodeError.self) {
            try PiRPCInboundRecord.decode(line: "{not json")
        }
        #expect(throws: PiRPCDecodeError.self) {
            try PiRPCInboundRecord.decode(line: #"{"type":"tool_execution_start","toolName":"read"}"#)
        }
        #expect(throws: PiRPCDecodeError.self) {
            try PiRPCInboundRecord.decode(line: #"{"type":"extension_ui_request","id":"1","method":"select","title":"Pick"}"#)
        }
    }

    @Test("JSONValue preserves booleans vs numbers and round-trips")
    func jsonValueRoundTrip() throws {
        let raw = #"{"n":null,"bTrue":true,"bFalse":false,"int":1,"zero":0,"float":1.5,"str":"hi","arr":[true,1,"x"],"obj":{"k":"v"}}"#
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
        #expect(decoded["n"] == .null)
        #expect(decoded["bTrue"] == .bool(true))
        #expect(decoded["bFalse"] == .bool(false))
        #expect(decoded["int"] == .number(1))
        #expect(decoded["zero"] == .number(0))
        #expect(decoded["float"] == .number(1.5))
        #expect(decoded["str"] == .string("hi"))
        #expect(decoded["arr"] == .array([.bool(true), .number(1), .string("x")]))
        #expect(decoded["obj"] == .object(["k": .string("v")]))

        let reencoded = try JSONEncoder().encode(decoded)
        let decodedAgain = try JSONDecoder().decode(JSONValue.self, from: reencoded)
        #expect(decoded == decodedAgain)
    }

    @Test("DiagnosticsLog enforces capacity and truncates/redacts summaries")
    func diagnosticsRingBuffer() {
        var log = DiagnosticsLog(capacity: 3)
        let longMessage = String(repeating: "a", count: 400)

        for i in 0..<5 {
            log.record(
                workerGeneration: WorkerGeneration(rawValue: UInt64(i)),
                category: .event,
                recordType: "agent_start",
                durationMs: Double(i) * 10,
                summary: "event \(i): \(longMessage)"
            )
        }

        let entries = log.entries
        #expect(entries.count == 3)
        #expect(entries.map(\.workerGeneration.rawValue) == [2, 3, 4])
        #expect(entries.allSatisfy { $0.summary.count <= 240 })
    }
}
