import Foundation
import RedEyeKit
import Testing

@Suite("PiRPC worker")
struct PiRPCWorkerTests {
    @Test func resolverCachesByCanonicalFileAndInvalidatesOnChange() async throws {
        try await inWorkspace { workspace in
            let executable = try script("pi", in: workspace, body: """
                #!/bin/sh
                printf 'probe\\n' >> "$(dirname "$0")/probes"
                printf '1.7.0+fixture\\n'
                """)
            let alias = workspace.appending(path: "alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: executable)
            let resolver = PiExecutableResolver(searchPath: [workspace.path])
            let first = try await resolver.resolve()
            let second = try await resolver.resolve(executableURL: alias)
            #expect(first.executableURL == executable.resolvingSymlinksInPath())
            #expect(first.version == PiVersion(major: 1, minor: 7, patch: 0))
            #expect(first == second)
            let probes = workspace.appending(path: "probes")
            #expect(try String(contentsOf: probes, encoding: .utf8) == "probe\n")

            _ = try script("pi", in: workspace, body: "#!/bin/sh\nprintf '1.8.2-rc.1\\n'\n")
            let updated = try await resolver.resolve()
            #expect(updated.version == PiVersion(major: 1, minor: 8, patch: 2, prerelease: "rc.1"))

            _ = try script("pi", in: workspace, body: "#!/bin/sh\nprintf '1.7.0-rc.1\\n'\n")
            await #expect(throws: PiExecutableResolverError.unsupportedVersion(
                executable, PiVersion(major: 1, minor: 7, patch: 0, prerelease: "rc.1")
            )) {
                try await resolver.resolve(executableURL: executable)
            }
        }
    }

    @Test func resolverDistinguishesMissingAndUnusableExecutables() async throws {
        try await inWorkspace { workspace in
            let resolver = PiExecutableResolver(searchPath: [])
            let missing = workspace.appending(path: "missing pi")
            await #expect(throws: PiExecutableResolverError.missingExecutable(missing)) {
                try await resolver.resolve(executableURL: missing)
            }
            try Data().write(to: missing)
            await #expect(throws: PiExecutableResolverError.notExecutable(missing)) {
                try await resolver.resolve(executableURL: missing)
            }
            let badProbe = try script("bad version", in: workspace, body: "#!/bin/sh\nprintf 'not a version\\n'\n")
            await #expect(throws: PiExecutableResolverError.probeFailed(badProbe)) {
                try await resolver.resolve(executableURL: badProbe)
            }
        }
    }

    @Test func launchOptionsBuildLiteralArgumentsAndRequireExplicitTrust() async throws {
        try await inWorkspace { workspace in
            let executable = workspace.appending(path: "pi")
            let options = PiWorkerLaunchOptions(executableURL: executable, workingDirectoryURL: workspace)
            #expect(try options.arguments == ["--mode", "rpc"])

            let session = workspace.appending(path: "session with spaces.jsonl")
            let resume = PiWorkerLaunchOptions(
                executableURL: executable, workingDirectoryURL: workspace, sessionMode: .resume(sessionFile: session),
                trustOverride: .approve
            )
            #expect(throws: PiWorkerLaunchError.missingSessionFile(session)) {
                try PiRPCWorker(options: resume)
            }
            try Data().write(to: session)
            #expect(try resume.arguments == ["--mode", "rpc", "--session", session.path, "--approve"])

            let ephemeral = PiWorkerLaunchOptions(
                executableURL: executable, workingDirectoryURL: workspace, sessionMode: .ephemeral,
                trustOverride: .noApprove, offline: true, model: "model $(literal)", provider: "provider",
                thinking: .high, extraFlags: ["--no-tools"]
            )
            #expect(try ephemeral.arguments == [
                "--mode", "rpc", "--no-session", "--no-approve", "--offline", "--model", "model $(literal)",
                "--provider", "provider", "--thinking", "high", "--no-tools"
            ])
            for flag in ["--approve", "--mode=json", "--session", "--"] {
                let conflicting = PiWorkerLaunchOptions(
                    executableURL: executable, workingDirectoryURL: workspace, extraFlags: [flag]
                )
                #expect(throws: PiWorkerLaunchError.conflictingFlag(flag)) {
                    try conflicting.arguments
                }
            }
        }
    }

    @Test func reversedReceiptsAreCorrelatedByID() async throws {
        try await withMockWorker("""
            first, second = receive(), receive()
            reply(second, second['name'])
            reply(first, first['name'])
            """) { worker in
            async let first = worker.send(.setSessionName(name: "first"), timeout: .seconds(3))
            async let second = worker.send(.setSessionName(name: "second"), timeout: .seconds(3))
            let (a, b) = try await (first, second)
            #expect(a.data == .string("first"))
            #expect(b.data == .string("second"))
            #expect(a.id != b.id)
            let events = await finishedEvents(worker)
            let receipts = events.compactMap { event -> String? in
                guard case let .inbound(.response(response)) = event else { return nil }
                return response.id
            }
            #expect(receipts.count == 2)
        }
    }

    @Test func dialogReplyAndAbortCanPassAnUnacknowledgedPrompt() async throws {
        try await withMockWorker("""
            prompt = receive()
            emit(type='extension_ui_request', method='input', id='dialog', title='Value')
            answer = receive()
            assert answer == {'type': 'extension_ui_response', 'id': 'dialog', 'value': 'private answer'}
            abort = receive()
            assert abort['type'] == 'abort'
            reply(abort, 'stopped')
            reply(prompt, 'handled')
            """) { worker in
            async let prompt = worker.send(.prompt(message: "private prompt"), timeout: .seconds(3))
            var events = worker.events.makeAsyncIterator()
            #expect(await events.next() == .inbound(.extensionUIRequest(
                .input(id: "dialog", title: "Value", placeholder: nil, timeout: nil)
            )))
            try await worker.sendExtensionUIResponse(.value(id: "dialog", value: "private answer"))
            let abort = try await worker.send(.abort, timeout: .seconds(3))
            let receipt = try await prompt
            #expect(abort.data == .string("stopped"))
            #expect(receipt.data == .string("handled"))
            let diagnostics = await worker.diagnostics.entries
            #expect(diagnostics.contains { $0.category == .response && $0.recordType == "prompt" && $0.durationMs != nil })
            #expect(!String(describing: diagnostics).contains("private"))
        }
    }

    @Test func crashDrainsFinalReceiptAndSettlesOnlyUnansweredWrittenCommand() async throws {
        try await withMockWorker("""
            first, second = receive(), receive()
            commands = {first['type']: first, second['type']: second}
            prompt = commands['prompt']
            reply(commands['get_messages'], 'final receipt')
            print(prompt['id'], file=sys.stderr, flush=True)
            sys.exit(23)
            """) { worker in
            async let prompt = worker.send(.prompt(message: "do not replay"), timeout: .seconds(3))
            async let messages = worker.send(.getMessages, timeout: .seconds(3))
            let receipt = try await messages
            #expect(receipt.data == .string("final receipt"))
            let events = await finishedEvents(worker)
            let id = try #require(events.compactMap { event -> String? in
                guard case let .stderrLine(line) = event else { return nil }
                return line
            }.first)
            do {
                _ = try await prompt
                Issue.record("A written prompt without a receipt must not succeed")
            } catch {
                #expect(error as? PiRPCWorkerError == .unknownOutcome(commandId: id, commandType: "prompt"))
            }
            #expect(events.last == .terminated(exitCode: 23, unexpected: true))
            await #expect(throws: PiRPCWorkerError.workerStopped) {
                try await worker.send(.getState, timeout: .seconds(1))
            }
        }
    }

    @Test func shutdownClosesStdinThenEscalatesToTermAndKill() async throws {
        try await withMockWorker("""
            def term(_signal, _frame):
                print('TERM', file=sys.stderr, flush=True)
            signal.signal(signal.SIGTERM, term)
            reply(receive(), 'ready')
            assert sys.stdin.read() == ''
            print('EOF', file=sys.stderr, flush=True)
            while True:
                signal.pause()
            """) { worker in
            let receipt = try await worker.send(.getState, timeout: .seconds(3))
            #expect(receipt.data == .string("ready"))
            await worker.shutdown()
            let events = await finishedEvents(worker)
            let stderr = events.compactMap { event -> String? in
                guard case let .stderrLine(line) = event else { return nil }
                return line
            }
            #expect(stderr == ["EOF", "TERM"])
            #expect(events.last == .terminated(exitCode: SIGKILL, unexpected: false))
        }
    }

    @Test func backpressuredStdinRejectsOverflowAndDoesNotWaitForTheReaderOnShutdown() async throws {
        try await withMockWorker("""
            assert sys.stdin.buffer.read(1) == b'{'
            emit(type='agent_start')
            while True:
                signal.pause()
            """, outboundQueueLimit: 1) { worker in
            let largePrompt = String(repeating: "x", count: 2 * 1024 * 1024)
            async let pending = worker.send(.prompt(message: largePrompt), timeout: .seconds(3))
            var events = worker.events.makeAsyncIterator()
            #expect(await events.next() == .inbound(.event(.agentStart)))
            await #expect(throws: PiRPCWorkerError.outboundQueueFull) {
                try await worker.send(.abort, timeout: .seconds(1))
            }
            await worker.shutdown()
            do {
                _ = try await pending
                Issue.record("A partial write must not produce a receipt")
            } catch let error as PiRPCWorkerError {
                guard case .unknownOutcome(_, "prompt") = error else {
                    Issue.record("Unexpected error: \(error)")
                    return
                }
            }
        }
    }

    @Test func simultaneousWorkersKeepGenerationsAndProtocolStreamsSeparate() async throws {
        let firstProgram = """
            import os
            assert os.path.basename(os.getcwd()).startswith('pi-rpc-test-')
            command = receive()
            print('{"type":"agent_start","detail":"private stderr"}', file=sys.stderr, flush=True)
            emit(type='extension_ui_request', id='dialog', method='unsupported-method')
            reply(command, 'first worker')
            """
        let secondProgram = "reply(receive(), 'second worker')"
        try await withMockWorker(firstProgram) { first in
            try await withMockWorker(secondProgram) { second in
                #expect(first.generation != second.generation)
                async let firstReceipt = first.send(.getState, timeout: .seconds(3))
                async let secondReceipt = second.send(.getState, timeout: .seconds(3))
                let (a, b) = try await (firstReceipt, secondReceipt)
                #expect(a.data == .string("first worker"))
                #expect(b.data == .string("second worker"))
                let events = await finishedEvents(first)
                #expect(events.contains(.stderrLine("{\"type\":\"agent_start\",\"detail\":\"private stderr\"}")))
                #expect(!events.contains(.inbound(.event(.agentStart))))
                #expect(events.contains(.decodeError("Pi sent an unsupported extension UI request.")))
                let diagnostics = await first.diagnostics.entries
                #expect(diagnostics.contains { $0.recordType == "stderr" })
                #expect(!String(describing: diagnostics).contains("private stderr"))
            }
        }
    }

    @Test func inboundBufferCapsDroppableEventsWhilePreservingCriticalEvents() async throws {
        try await withMockWorker("""
            command = receive()
            for i in range(20):
                emit(type='message_update', assistantMessageEvent={'type': 'text_delta', 'contentIndex': 0, 'delta': f'd{i}'})
            emit(type='extension_ui_request', method='confirm', id='dlg-1', title='Confirm', message='Proceed?')
            for i in range(20):
                print(f'err-{i}', file=sys.stderr, flush=True)
            emit(type='queue_update', steering=['s1'], followUp=['f1'])
            for i in range(20, 40):
                emit(type='message_update', assistantMessageEvent={'type': 'text_delta', 'contentIndex': 0, 'delta': f'd{i}'})
            emit(type='agent_settled', aborted=False)
            reply(command, 'done')
            sys.stdout.flush()
            sys.stderr.flush()
            sys.stdin.read()
            """, inboundEventBufferLimit: 8) { worker in
            let response = try await worker.send(.getState, timeout: .seconds(3))
            #expect(response.data == .string("done"))
            await worker.shutdown()
            let events = await finishedEvents(worker)
            let droppableCount = events.filter { event in
                switch event {
                case .stderrLine, .inbound(.event(.messageUpdate)):
                    true
                default:
                    false
                }
            }.count
            #expect(droppableCount <= 8)
            #expect(events.contains(.inbound(.extensionUIRequest(
                .confirm(id: "dlg-1", title: "Confirm", message: "Proceed?", timeout: nil)
            ))))
            #expect(events.contains(.inbound(.event(.queueUpdate(steering: ["s1"], followUp: ["f1"])))))
            #expect(events.contains(.inbound(.event(.agentSettled(aborted: false)))))
            #expect(events.contains(.inbound(.response(response))))
            #expect(events.last == .terminated(exitCode: 0, unexpected: false))
            let overflowEntries = await worker.diagnostics.entries.filter {
                $0.recordType == "inbound_buffer_overflow"
            }
            #expect(overflowEntries.count == 1)
            #expect(!overflowEntries[0].summary.contains("err-"))
            #expect(!overflowEntries[0].summary.contains("d0"))
        }
    }

    @Test func installedPiReportsSessionStateAndExitsOnEOF() async throws {
        try await inWorkspace { workspace in
            let resolver = PiExecutableResolver()
            let installed = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share/npm/bin/pi")
            let override = FileManager.default.isExecutableFile(atPath: installed.path) ? installed : nil
            let pi = try await resolver.resolve(executableURL: override)
            let worker = try PiRPCWorker(options: PiWorkerLaunchOptions(
                executableURL: pi.executableURL, workingDirectoryURL: workspace, sessionMode: .ephemeral,
                trustOverride: .noApprove, offline: true,
                extraFlags: [
                    "--no-context-files", "--no-extensions", "--no-tools", "--no-skills",
                    "--no-prompt-templates", "--no-themes", "--agent-dir", workspace.appending(path: "agent").path
                ]
            ))
            try await withShutdown(worker) {
                let response = try await worker.send(.getState, timeout: .seconds(10))
                #expect(response.command == "get_state")
                #expect(response.success)
                let state = try response.decodeSessionState()
                #expect(!state.sessionId.isEmpty)
                #expect(state.sessionFile == nil)
                #expect(!state.isStreaming)
                #expect(state.messageCount == 0)
                await worker.shutdown()
                let events = await finishedEvents(worker)
                #expect(events.last == .terminated(exitCode: 0, unexpected: false))
            }
        }
    }
}

private func inWorkspace(_ body: (URL) async throws -> Void) async throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build")
    let workspace = root.appending(path: "pi-rpc-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    try await body(workspace)
}

private func script(_ name: String, in workspace: URL, body: String) throws -> URL {
    let url = workspace.appending(path: name)
    try body.write(to: url, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
}

private func withMockWorker(
    _ program: String, outboundQueueLimit: Int = 16, inboundEventBufferLimit: Int = 1024,
    body: (PiRPCWorker) async throws -> Void
) async throws {
    try await inWorkspace { workspace in
        let fixture = try script("scripted pi", in: workspace, body: """
            #!/usr/bin/env python3
            import json, signal, sys

            signal.alarm(8)

            def receive():
                return json.loads(sys.stdin.readline())

            def emit(**record):
                print(json.dumps(record), flush=True)

            def reply(command, data):
                emit(type='response', id=command['id'], command=command['type'], success=True, data=data)

            \(program)
            """)
        let worker = try PiRPCWorker(options: PiWorkerLaunchOptions(
            executableURL: fixture, workingDirectoryURL: workspace,
            outboundQueueLimit: outboundQueueLimit, inboundEventBufferLimit: inboundEventBufferLimit
        ))
        try await withShutdown(worker) { try await body(worker) }
    }
}

private func withShutdown(_ worker: PiRPCWorker, body: () async throws -> Void) async throws {
    do {
        try await body()
    } catch {
        await worker.shutdown()
        throw error
    }
    await worker.shutdown()
    let probe = kill(worker.processIdentifier, 0)
    let probeError = errno
    #expect(probe == -1)
    #expect(probeError == ESRCH)
}

private func finishedEvents(_ worker: PiRPCWorker) async -> [PiRPCWorkerEvent] {
    var result: [PiRPCWorkerEvent] = []
    for await event in worker.events {
        result.append(event)
    }
    return result
}
